#!/usr/bin/env bash
# Simulation harness for fe's bundled scripts (plugins/fe/scripts and the fix-breaking-changes
# skill script). No network, no store: theme-json runs against a stub runner; shopify-admin-gql
# runs against PATH shims of `shopify` and `curl`; worktree-theme runs on scratch git repos.
# Exit 0 = all green.
set -u

# Hermetic env: the store/token vars are read as an escape hatch by the scripts under test, so an
# exported real token would
# reach the fake CLI (and the case's argv log) instead of the fixture value; SHOPIFY_ADMIN_API_VERSION
# is the same kind of hatch, and its whole point is to displace the default version G47c pins. Same
# for the two switches README tells developers to keep in settings.json → "env" (which Claude Code
# exports to the Bash tool): FE_GQL_PROBE_CACHE=0 turns the probe-cache cases red, and an ambient
# TOML_PATH re-targets every case that relies on the repo fixture toml. FE_PROFILE is the same
# hazard one level up: it is the profile probe's own override, so an exported one would answer
# every PP case before detection ever ran.
unset SHOPIFY_CLI_THEME_TOKEN SHOPIFY_STORE \
      FE_GQL_PROBE_CACHE TOML_PATH SHOPIFY_ADMIN_API_VERSION SHOPIFY_FLAG_ENVIRONMENT \
      FE_PROFILE FE_CPT_THROTTLE_WAITS FE_CPT_OVERLAY_VERIFY FE_CPT_OVERLAY_VERIFY_WAIT \
      FE_THEME_JSON_VERIFY FE_THEME_JSON_VERIFY_WAIT FE_THEME_JSON_CLI_WAIT

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GQL="$ROOT/plugins/fe/scripts/shopify-admin-gql.sh"
TJ="$ROOT/plugins/fe/scripts/theme-json.sh"
CPT="$ROOT/plugins/fe/scripts/create-preview-theme.sh"
COMMON="$ROOT/plugins/fe/scripts/_shopify-common.sh"
WTT="$ROOT/plugins/fe/scripts/worktree-theme.sh"
STL="$ROOT/plugins/fe/scripts/session-theme.sh"
FBC="$ROOT/plugins/fe/skills/fix-breaking-changes/scripts/fix-breaking-changes.template.js"
BASH_BIN="$(command -v bash)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# A real ~/.config/domaine/env on this machine would inject switches into every case (the
# scripts under test read it via domaine_env) — point the global layer at a
# sandbox. It sits under $TMP so the trap above owns its removal; a PID-suffixed path beside it
# would outlive the run. The EV cases below set their own.
export XDG_CONFIG_HOME="$TMP/xdg"

pass=0; fail=0; failures=""
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); failures="${failures}  [$1] $2
"; }
# assert <label> <want-rc> <got-rc> <stderr-file> [required-stderr-substring]
assert() {
  local label="$1" want="$2" got="$3" errf="$4" substr="${5-}"
  if [ "$got" -ne "$want" ]; then
    bad "$label" "exit $got, want $want :: $(head -c 200 "$errf" | tr '\n' ' ')"; return
  fi
  if [ -n "$substr" ] && ! grep -q "$substr" "$errf"; then
    bad "$label" "stderr missing '$substr' :: $(head -c 200 "$errf" | tr '\n' ' ')"; return
  fi
  ok
}

# A PATH of symlinks to exactly the tools a script uses is the only way to make `command -v <x>`
# fail on a normal machine (the degradation cases: no perl, no node). The omitted tool is filtered
# out of the list too, so a later edit of a list cannot silently put it back.
path_without() { # path_without <dir> <tool-to-omit> <tools…>
  local dir="$1" omit="$2" b p
  shift 2
  mkdir -p "$dir"
  for b in "$@"; do
    [ "$b" = "$omit" ] && continue
    p="$(command -v "$b" 2>/dev/null)" && ln -sf "$p" "$dir/$b"
  done
  return 0
}

# ---------------------------------------------- theme-json.sh against a stub runner --
TJDIR="$TMP/tj"; mkdir -p "$TJDIR"
cp "$TJ" "$TJDIR/theme-json.sh"
cp "$COMMON" "$TJDIR/"   # sourced from the script's own dir — every fixture copy needs it beside
cat > "$TJDIR/shopify-admin-gql.sh" <<'STUB'
#!/usr/bin/env bash
# stub runner — answers by query content; FAKE_ROLE controls the theme role,
# FAKE_RUNNER_MODE simulates the runner's exit-3 stderr contracts. TJ_GQL_LOG records one argv line
# per call — the --file vetting cases assert the OPPOSITE (nothing was read or written), and "no
# output" alone would also be what a broken stub looks like; T52 reads the line itself.
# FAKE_THEMES_DIR (locate cases): the themes listing is $FAKE_THEMES_DIR/<--store>, and a store
# with no file there fails the way an unreachable store does.
set -u
if [ -n "${TJ_GQL_LOG:-}" ]; then printf '%s\n' "$*" >> "$TJ_GQL_LOG"; fi
case "${FAKE_RUNNER_MODE:-ok}" in
  mutfail) echo "error=store_execute_failed_mutation (stub)" >&2; exit 3 ;;
  nocreds) echo "error=no_admin_token" >&2
           command -v shopify >/dev/null 2>&1 || echo "error=shopify_cli_not_found" >&2; exit 3 ;;
  # an Admin token minted for another store: the Admin API answers 401
  http401) echo "error=http_401 url=https://x/admin/api/graphql.json" >&2; exit 5 ;;
  # the runner's OTHER exit-3 credential refusal: a token that cannot be an admin token at all
  badtoken) echo "error=invalid_admin_token source=.env (not an Admin API access token)" >&2; exit 3 ;;
  # two concatenated envelopes: valid JSON documents, but not ONE envelope
  twodocs) for _ in 1 2; do
             printf '{"data":{"theme":{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"%s","files":{"nodes":[{"filename":"templates/product.json","updatedAt":"now","body":{"content":"{}"}}],"userErrors":[]}}}}\n' "${FAKE_ROLE:-DEVELOPMENT}"
           done; exit 0 ;;
  errenv)  big=$(printf 'p%.0s' $(seq 1 9000))
           printf '{"errors":[{"message":"boom"}],"data":{"theme":{"pad":"%s"}}}\n' "$big"; exit 0 ;;
  notjson) echo "<<<not json>>>"; exit 0 ;;
  denied)  printf '{"errors":[{"message":"ACCESS_DENIED: read_themes is required"}]}\n'; exit 0 ;;
  # valid JSON that is not an object: the errors probe cannot apply and the shape checks decide
  array)   printf '[1,2]\n'; exit 0 ;;
  scalar)  printf 'null\n'; exit 0 ;;
  # exit 0 with NO output — parses fine, yields no value
  empty)   exit 0 ;;
esac
Q=""; ST=""; VF=""
while [ $# -gt 0 ]; do case "$1" in --query) Q="$2"; shift 2 ;; --store) ST="$2"; shift 2 ;; --variables-file) VF="$2"; shift 2 ;; *) shift ;; esac; done
role="${FAKE_ROLE:-DEVELOPMENT}"
# where-used: FAKE_WU_PAGE1 / FAKE_WU_PAGE2 (files) answer the first page and the `after` page;
# a --store equal to FAKE_WU_FAIL_STORE fails the way an unreachable store does, one equal to
# FAKE_WU_401_STORE answers 401 (an Admin token minted for another store), one equal to
# FAKE_WU_NOTHEME_STORE does not hold the theme
if grep -q FeWhereUsedFiles "$Q"; then
  [ -z "${FAKE_WU_FAIL_STORE:-}" ] || [ "$FAKE_WU_FAIL_STORE" != "$ST" ] || { echo "error=stub_store_unreachable store=$ST" >&2; exit 5; }
  [ -z "${FAKE_WU_401_STORE:-}" ] || [ "$FAKE_WU_401_STORE" != "$ST" ] || { echo "error=http_401 url=https://x/admin/api/graphql.json" >&2; exit 5; }
  [ -z "${FAKE_WU_NOTHEME_STORE:-}" ] || [ "$FAKE_WU_NOTHEME_STORE" != "$ST" ] || { printf '{"data":{"shop":{"myshopifyDomain":"%s"},"theme":null}}\n' "$ST"; exit 0; }
  if grep -q '"after"' "$VF"; then cat "$FAKE_WU_PAGE2"; else cat "$FAKE_WU_PAGE1"; fi
  exit 0
fi
if grep -q FeThemesList "$Q" && [ -n "${FAKE_THEMES_DIR:-}" ]; then
  [ -f "$FAKE_THEMES_DIR/$ST" ] || { echo "error=stub_store_unreachable store=$ST" >&2; exit 5; }
  cat "$FAKE_THEMES_DIR/$ST"
elif grep -q FeThemesList "$Q"; then
  printf '{"data":{"themes":{"nodes":[{"id":"gid://shopify/OnlineStoreTheme/1","name":"Live","role":"MAIN"},{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"DEVELOPMENT"}]}}}\n'
elif grep -q FeThemeFileGet "$Q"; then
  case "${FAKE_GET_MODE:-}" in
    notheme) printf '{"data":{"theme":null}}\n'; exit 0 ;;
    ue) printf '{"data":{"theme":{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"%s","files":{"nodes":[],"userErrors":[{"filename":"templates/product.json","code":"NOT_FOUND"}]}}}}\n' "$role"; exit 0 ;;
    nobody) printf '{"data":{"theme":{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"%s","files":{"nodes":[{"filename":"templates/product.json","updatedAt":"now","body":{}}],"userErrors":[]}}}}\n' "$role"; exit 0 ;;
    # the READ-BACK failing on its own after a committed mutation: Admin API throttling right
    # after a write is an ordinary condition, and a 5xx comes back as an HTML body
    throttled) printf '{"errors":[{"message":"Throttled","extensions":{"code":"THROTTLED"}}]}\n'; exit 0 ;;
    gethtml)   printf '<html><body>502 Bad Gateway</body></html>\n'; exit 0 ;;
    # …and the same 5xx on the FIRST read-back only (FAKE_GET_COUNT counts read-backs, since no
    # other query reaches this branch): the retry falls through to the FAKE_BODY_FILE answer
    gethtml1)
      n=1
      if [ -n "${FAKE_GET_COUNT:-}" ]; then
        n=$(( $(cat "$FAKE_GET_COUNT" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" > "$FAKE_GET_COUNT"
      fi
      [ "$n" -eq 1 ] && { printf '<html><body>502 Bad Gateway</body></html>\n'; exit 0; } ;;
  esac
  if [ -n "${FAKE_BODY_FILE:-}" ]; then
    jq -nc --arg role "$role" --rawfile b "$FAKE_BODY_FILE" \
      '{data:{theme:{id:"gid://shopify/OnlineStoreTheme/2",name:"Dev",role:$role,files:{nodes:[{filename:"templates/product.json",updatedAt:"now",body:{content:$b}}],userErrors:[]}}}}'
  elif [ -n "${FAKE_BIG:-}" ]; then
    big=$(printf 'x%.0s' $(seq 1 9000))
    printf '{"data":{"theme":{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"%s","files":{"nodes":[{"filename":"templates/product.json","updatedAt":"now","body":{"content":"%s"}}],"userErrors":[]}}}}\n' "$role" "$big"
  else
    printf '{"data":{"theme":{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"%s","files":{"nodes":[{"filename":"templates/product.json","updatedAt":"now","body":{"content":"{\\"a\\":1}"}}],"userErrors":[]}}}}\n' "$role"
  fi
elif grep -q FeThemeMeta "$Q"; then
  printf '{"data":{"theme":{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"%s"}}}\n' "$role"
elif grep -q FeThemeFileSet "$Q"; then
  if [ -n "${FAKE_UE:-}" ]; then
    printf '{"data":{"themeFilesUpsert":{"upsertedThemeFiles":[],"userErrors":[{"field":["files"],"message":"nope","code":"ERROR"}]}}}\n'
  else
    printf '{"data":{"themeFilesUpsert":{"upsertedThemeFiles":[{"filename":"templates/product.json"}],"userErrors":[]}}}\n'
  fi
else
  echo "error=stub_unknown_query" >&2; exit 5
fi
STUB
chmod +x "$TJDIR/theme-json.sh" "$TJDIR/shopify-admin-gql.sh"

E="$TMP/err"; O="$TMP/out"

# T1 (bug): a failed --out write is a hard stop, not ok=saved
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json \
  --out "$TMP/no/such/dir/x.json" >"$O" 2>"$E" || rc=$?
assert T1-out-write-failed 5 "$rc" "$E" "error=out_write_failed"

# T2: a good --out still works and lands the exact body
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json \
  --out "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$TMP/snap.json")" = '{"a":1}' ]; then ok; else bad T2-out-ok "rc=$rc body=$(cat "$TMP/snap.json" 2>/dev/null)"; fi

# T3 (bug): an invalid --role is a usage error, not a silent empty list
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" themes --role dev >"$O" 2>"$E" || rc=$?
assert T3-invalid-role 2 "$rc" "$E" "error=invalid_role"

# T4: a valid --role filters
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" themes --role development >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c Dev "$O")" = 1 ] && ! grep -q Live "$O"; then ok; else bad T4-role-filter "rc=$rc out=$(cat "$O")"; fi

# T5: live-theme write still refused (regression)
rc=0; FAKE_ROLE=MAIN "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
assert T5-live-refused 4 "$rc" "$E" "live_theme_write_refused"
# T5b (bug): the gql guard compared the role literally against MAIN, so every other spelling the
# Admin API or a cached listing can carry walked straight into a live-theme write. It now shares
# the themecli branch's rule (live|main, any case).
for r in main Main live Live; do
  rc=0; FAKE_ROLE="$r" "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
    --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
  assert "T5b-gql-live-refused-$r" 4 "$rc" "$E" "live_theme_write_refused"
done
# T5c: a non-live role still writes — the widened rule must not swallow the ordinary target
rc=0; FAKE_ROLE=UNPUBLISHED "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":"upserted"' "$O"; then ok
else bad T5c-gql-unpublished-writes "rc=$rc out=$(head -c 160 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T6: dev-theme write goes through the stub (regression)
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":"upserted"' "$O"; then ok; else bad T6-set-ok "rc=$rc out=$(cat "$O")"; fi

# T7 (bug): themes list no longer truncates at 50
if grep -q 'first: 250' "$TJDIR/theme-json.sh"; then ok; else bad T7-first-250 "themes query still first: 50"; fi

# T8 (pin): --role live maps to the GraphQL enum MAIN at dispatch (theme-json.sh:328) —
# subtle enough that a review already misread it as broken once
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" themes --role live >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q Live "$O" && ! grep -q Dev "$O"; then ok; else bad T8-role-live "rc=$rc out=$(cat "$O")"; fi

# themecli shim for the auto-fallback cases — records every invocation
TJSHIM="$TMP/tjshim"; mkdir -p "$TJSHIM"
cat > "$TJSHIM/shopify" <<'FAKE'
#!/usr/bin/env bash
touch "${TJ_CLI_MARKER:-/dev/null}"
# TJ_CLI_LOG records argv + the token the script exported, so the toml-extractor cases can
# assert what actually reached the CLI (the token value is a fixture, never a real secret)
if [ -n "${TJ_CLI_LOG:-}" ]; then
  printf 'argv=%s\n' "$*" >> "$TJ_CLI_LOG"
  printf 'token=%s\n' "${SHOPIFY_CLI_THEME_TOKEN:-}" >> "$TJ_CLI_LOG"
  printf 'no_input=%s\n' "${SHOPIFY_FLAG_NO_INPUT:-}" >> "$TJ_CLI_LOG"
fi
# --path/--only are parsed so `theme pull` can materialize a file the way the real CLI does —
# that pull IS the `set` read-back verify. TJ_PULL_BODY (a file) becomes <path>/<only>;
# TJ_PULL_BODY_1 overrides it for the FIRST pull only (the read-after-write race the retry
# covers) and needs TJ_PULL_COUNT, which also records how many pulls a case triggered — the
# only way to assert that FE_THEME_JSON_VERIFY=0 pulls nothing. With no body set the pull
# "succeeds" and produces no file (the unreadable-read-back path). TJ_PUSH_SAVE captures the
# pushed bytes (point TJ_PULL_BODY at it for the round-trip); TJ_PUSH_JSON overrides the
# --json envelope the push prints, TJ_PUSH_STDERR (a file) is what it prints on stderr and
# TJ_PUSH_RC its exit status. TJ_PULL_FAIL makes every pull fail the way a 503 does.
# TJ_LIST_FAIL / TJ_PULL_FAIL / TJ_PUSH_FAIL make that call fail: `401` reproduces the CLI's
# box-drawing auth rejection (a Theme Access token minted for a DIFFERENT store); for list, `reqid`
# and `ts` are plain failures whose text merely contains the digits 401; anything else is a plain
# failure (a pull's is the 503 shape). `json401` (list, push) is CLI 4.x under --json: the same
# rejection as an {"error":{"message":…}} envelope on STDOUT with stderr empty; `json0` (list) is
# that envelope with exit 0; `session` (list) is a CLI with no usable login. `device0`/`device1`
# (list, push) are an expired session's device-code login — the link line on stdout, the failure on
# stderr — ending in exit 0/1; `noinput` (list) is that session under SHOPIFY_FLAG_NO_INPUT (an
# immediate refusal, exit 1); `devicehang` (list) prints the link and blocks, `hang` (list, pull)
# blocks silently. `auth504` (list) is the auth service's HTTP 504; `auth504then<v>` is that 504 on the
# first listing and <v> (`ok`, or any value above) on every later one — TJ_LIST_COUNT (a file) counts
# the listings and is required for it. TJ_STDIN_LOG receives whatever the CLI could read on stdin. Like the real CLI under
# SHOPIFY_FLAG_NO_INPUT, push refuses a --path that is not theme-shaped (config, layout, sections,
# templates: the 3.x and 4.x sets together) and pull one that is neither empty nor theme-shaped.
[ -z "${TJ_STDIN_LOG:-}" ] || cat > "$TJ_STDIN_LOG"
TJ_DEV_LINK='{"level":"info","message":"Opened link to start the auth process: https://accounts.shopify.com/activate-with-code?device_code%5Buser_code%5D=FAKE-CODE"}'
path=""; only=""; prev=""
for a in "$@"; do
  case "$prev" in --path) path="$a" ;; --only) only="$a" ;; esac
  prev="$a"
done
tj_theme_dir() { local d; for d in config layout sections templates; do [ -d "${path:-.}/$d" ] || return 1; done; }
tj_not_theme_dir() {
  echo "It doesn't seem like you're running this command in a theme directory." >&2
  [ -z "${SHOPIFY_FLAG_NO_INPUT:-}" ] || { echo 'This command must run from a theme directory when user input is unavailable.' >&2; exit 1; }
}
case "$*" in
  *"theme list"*)
    ln=1
    if [ -n "${TJ_LIST_COUNT:-}" ]; then
      ln=$(( $(cat "$TJ_LIST_COUNT" 2>/dev/null || echo 0) + 1 )); printf '%s' "$ln" > "$TJ_LIST_COUNT"
    fi
    lf="${TJ_LIST_FAIL:-}"
    case "$lf" in auth504then*) if [ "$ln" -eq 1 ]; then lf=auth504; else lf="${lf#auth504then}"; fi ;; esac
    case "$lf" in
      ''|ok) ;;
      auth504) echo 'Received invalid response from authentication service (HTTP 504).' >&2; exit 1 ;;
      401) printf '%s\n' '╭─ error ───────────────────────────────╮' \
                          '│                                       │' \
                          '│  401 undefined                        │' \
                          '│                                       │' \
                          '╰───────────────────────────────────────╯' >&2; exit 1 ;;
      reqid) echo 'Error: network unreachable (request_id: 7d401ef2-aaaa)' >&2; exit 1 ;;
      ts)  echo 'Error: push failed at 12:34:56.401 (id ab-401-cd)' >&2; exit 1 ;;
      json401) printf '%s\n' '{"error":{"type":"abort","message":"Error connecting to your store x.myshopify.com: GraphQL Error (Code: 401): [API] Invalid API key or access token 401 undefined"}}'; exit 1 ;;
      json0) printf '%s\n' '{"error":{"type":"abort","message":"Error: something odd"}}'; exit 0 ;;
      session) echo 'To run this command, log in to Shopify. Run `shopify auth login`.' >&2; exit 1 ;;
      device0|device1) printf '%s\n' "$TJ_DEV_LINK"; echo 'Device authorization failed: Token expired. Please try again.' >&2
                       exit "${lf#device}" ;;
      noinput) echo 'To run this command, log in to Shopify.'
               echo 'Authorization is required to continue, but the current environment does not support interactive prompts.' >&2; exit 1 ;;
      devicehang) printf '%s\n' "$TJ_DEV_LINK"; sleep 20; exit 0 ;;
      hang) sleep 20; exit 0 ;;
      *)   echo 'Error: getaddrinfo ENOTFOUND (network unreachable)' >&2; exit 1 ;;
    esac
    if [ -n "${TJ_LIST_JSON:-}" ]; then printf '%s\n' "$TJ_LIST_JSON"
    else printf '[{"id":2,"name":"Dev","role":"development"}]\n'; fi ;;
  *"theme push"*)
    tj_theme_dir || tj_not_theme_dir
    [ "${TJ_PUSH_FAIL:-}" = 401 ] && { printf '%s\n' '│  401 undefined  │' >&2; exit 1; }
    case "${TJ_PUSH_FAIL:-}" in device0|device1)
      printf '%s\n' "$TJ_DEV_LINK" >&2; echo 'Device authorization failed: Token expired. Please try again.' >&2
      printf '{}\n'; exit "${TJ_PUSH_FAIL#device}" ;; esac
    [ "${TJ_PUSH_FAIL:-}" = json401 ] && { printf '%s\n' '{"error":{"type":"abort","message":"GraphQL Error (Code: 401): Invalid API key or access token 401 undefined"}}'; exit 1; }
    if [ -n "${TJ_PUSH_SAVE:-}" ] && [ -n "$path" ] && [ -n "$only" ]; then cp "$path/$only" "$TJ_PUSH_SAVE"; fi
    pj="${TJ_PUSH_JSON:-}"; [ -n "$pj" ] || pj='{}'
    [ -z "${TJ_PUSH_STDERR:-}" ] || cat "$TJ_PUSH_STDERR" >&2
    printf '%s\n' "$pj"
    [ -z "${TJ_PUSH_RC:-}" ] || exit "$TJ_PUSH_RC" ;;
  *"theme pull"*)
    [ -z "$(ls -A "${path:-.}")" ] || tj_theme_dir || tj_not_theme_dir
    [ "${TJ_PULL_FAIL:-}" = 401 ] && { printf '%s\n' '│  401 undefined  │' >&2; exit 1; }
    [ "${TJ_PULL_FAIL:-}" = hang ] && { sleep 20; exit 0; }
    [ -n "${TJ_PULL_FAIL:-}" ] && { echo "Error: could not pull (503)" >&2; exit 1; }
    # TJ_PULL_TREE (a dir): a glob pull (where-used) — the whole tree lands under --path
    if [ -n "${TJ_PULL_TREE:-}" ] && [ -n "$path" ]; then cp -R "$TJ_PULL_TREE/." "$path/"; exit 0; fi
    n=1
    if [ -n "${TJ_PULL_COUNT:-}" ]; then
      n=$(( $(cat "$TJ_PULL_COUNT" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" > "$TJ_PULL_COUNT"
    fi
    src="${TJ_PULL_BODY:-}"
    if [ "$n" -eq 1 ] && [ -n "${TJ_PULL_BODY_1:-}" ]; then src="${TJ_PULL_BODY_1}"; fi
    if [ -n "$src" ] && [ -n "$path" ] && [ -n "$only" ]; then
      mkdir -p "$path/$(dirname "$only")"; cp "$src" "$path/$only"
    fi ;;
esac
exit 0
FAKE
chmod +x "$TJSHIM/shopify"

# T9 (bug): runner exit 3 for an ATTEMPTED mutation must NOT fall back to themecli
# (a re-push could double-apply); the runner's stderr propagates instead
rc=0; M9="$TMP/tj9"; TJ_CLI_MARKER="$M9" FAKE_RUNNER_MODE=mutfail SHOPIFY_CLI_THEME_TOKEN=fake \
  PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" --store test.myshopify.com >"$O" 2>"$E" || rc=$?
assert T9-mutfail-no-cli-fallback 3 "$rc" "$E" "store_execute_failed_mutation"
if [ ! -f "$M9" ]; then ok; else bad T9b-cli-untouched "themecli invoked after an attempted mutation"; fi

# T10: runner exit 3 for MISSING credentials still falls back to themecli
# (TJ_PULL_BODY = the payload: the read-back verify has to find the file it just pushed)
rc=0; M10="$TMP/tj10"; TJ_CLI_MARKER="$M10" FAKE_RUNNER_MODE=nocreds SHOPIFY_CLI_THEME_TOKEN=fake \
  TJ_PULL_BODY="$TMP/snap.json" \
  PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$M10" ] && grep -q themecli "$O"; then ok; else bad T10-nocreds-fallback "rc=$rc out=$(cat "$O") err=$(head -c 150 "$E" | tr '\n' ' ')"; fi

# T11 (2026-07 token audit): a small inline get still prints the body verbatim
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(head -1 "$O")" = '{"a":1}' ]; then ok; else bad T11-small-inline "rc=$rc out=$(head -c 100 "$O")"; fi

# T12: an inline body over 8 KB is suppressed when CAPTURED (command substitution = pipe)
rc=0; outv="$(FAKE_BIG=1 "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json 2>"$E")" || rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$outv" | grep -q 'note=large_file' \
   && ! printf '%s' "$outv" | grep -q 'xxxxxxxx'; then ok
else bad T12-large-suppressed "rc=$rc out=$(printf '%s' "$outv" | head -c 120)"; fi
# T12d: the note names the form jq can read — a raw --out keeps Shopify's /*…*/ banner, which jq refuses
if printf '%s' "$outv" | grep -q 're-run with --out <path> --strip-comments (plain --out is the raw byte-exact snapshot'; then ok
else bad T12d-large-hint-strip "out=$(printf '%s' "$outv" | head -c 300)"; fi

# T12b: an improvised `get > snap.json` of a large file is FAIL-CLOSED — the captured
# note is self-describing and not valid JSON, so a later `set --from` refuses it before
# any upload (real snapshots use --out)
rc=0; FAKE_BIG=1 "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json >"$TMP/redir.json" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'NOT the file content' "$TMP/redir.json" \
   && ! jq empty "$TMP/redir.json" >/dev/null 2>&1; then ok
else bad T12b-redirect-failclosed "rc=$rc head=$(head -c 100 "$TMP/redir.json" 2>/dev/null)"; fi
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/redir.json" >"$O" 2>"$E" || rc=$?
assert T12c-note-restore-refused 2 "$rc" "$E" "error=from_file_invalid_json"

# T13: the same large body with --out saves the full bytes (no suppression on that path)
rc=0; FAKE_BIG=1 "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json \
  --out "$TMP/big.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(wc -c < "$TMP/big.json" | tr -d ' ')" -ge 9000 ]; then ok; else bad T13-large-out "rc=$rc bytes=$(wc -c < "$TMP/big.json" 2>/dev/null)"; fi

# T14: a GraphQL error envelope prints the errors head only — partial data stays at log=
rc=0; FAKE_RUNNER_MODE=errenv "$BASH_BIN" "$TJDIR/theme-json.sh" themes >"$O" 2>"$E" || rc=$?
assert T14-errenv-exit 5 "$rc" "$E" "error=gql_errors"
if grep -q '"errors"' "$O" && ! grep -q 'pppppppp' "$O"; then ok; else bad T14b-data-stripped "out=$(head -c 150 "$O")"; fi
lf="$(grep -o 'log=/[^ ]*' "$E" | head -1 | cut -d= -f2)"
if [ -n "$lf" ] && grep -q 'pppppppp' "$lf"; then ok; else bad T14c-log-full "log=$lf missing the full envelope"; fi

# T15: upsert userErrors — the parsed errors + log= replace the full envelope on stdout
rc=0; FAKE_UE=1 "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
assert T15-ue-exit 5 "$rc" "$E" "error=upsert_user_errors"
if [ ! -s "$O" ] && grep -q 'log=' "$E"; then ok; else bad T15b-stdout-clean "out=$(head -c 120 "$O")"; fi

# T16: a non-JSON runner response is truncated to a 600-byte head + log=
rc=0; FAKE_RUNNER_MODE=notjson "$BASH_BIN" "$TJDIR/theme-json.sh" themes >"$O" 2>"$E" || rc=$?
assert T16-notjson-exit 5 "$rc" "$E" "error=non_json_response"
if grep -q 'log=' "$E" && [ ! -s "$O" ]; then ok; else bad T16b-log-and-clean-stdout "out=$(head -c 100 "$O")"; fi

# T17 (bug): --strip-comments is JSON-aware. A `/*` inside a custom_css string plus a `*/`
# inside a LATER value used to delete every key between them and still emit valid JSON, so
# the `set --from` guard passed and the corrupted settings were uploaded.
BF="$TMP/strip"; mkdir -p "$BF"
printf '%s' '/* banner
   do not edit */
{ "current": {
  "logo_width": 120,
  "custom_css": ".hero{color:red} /* TODO finish",
  "keep_me_a": "a",
  "keep_me_b": "b",
  "aspect_note": "never 4:3 */ ok",
  "footer_text": "Free over $50" } }' > "$BF/corrupt.json"
rc=0; FAKE_BODY_FILE="$BF/corrupt.json" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file config/settings_data.json --strip-comments --out "$BF/stripped.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && jq empty "$BF/stripped.json" >/dev/null 2>&1 \
   && [ "$(jq -r '.current | keys_unsorted | length' "$BF/stripped.json" 2>/dev/null)" = 6 ] \
   && [ "$(jq -r '.current.custom_css' "$BF/stripped.json" 2>/dev/null)" = '.hero{color:red} /* TODO finish' ] \
   && [ "$(jq -r '.current.aspect_note' "$BF/stripped.json" 2>/dev/null)" = 'never 4:3 */ ok' ] \
   && ! grep -q 'do not edit' "$BF/stripped.json"; then ok
else bad T17-strip-json-aware "rc=$rc keys=$(jq -r '.current|keys_unsorted|join(",")' "$BF/stripped.json" 2>/dev/null) css=$(jq -r '.current.custom_css' "$BF/stripped.json" 2>/dev/null)"; fi

# T17b: the milder always-on case — a BALANCED css comment inside a string value is content,
# not a banner; only comments outside strings may go
printf '%s' '/* banner */
{"current":{"custom_css":".x{} /* agency override — do not remove */ .y{}"}}' > "$BF/inline.json"
rc=0; FAKE_BODY_FILE="$BF/inline.json" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file config/settings_data.json --strip-comments --out "$BF/inline.out" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(jq -r '.current.custom_css' "$BF/inline.out" 2>/dev/null)" = '.x{} /* agency override — do not remove */ .y{}' ] \
   && [ "$(head -c 1 "$BF/inline.out")" = '{' ]; then ok
else bad T17b-strip-keeps-inline-comment "rc=$rc css=$(jq -r '.current.custom_css' "$BF/inline.out" 2>/dev/null)"; fi

# T18 (bug): the `set --from` json guard strips comments the same JSON-aware way — a file that
# only LOOKS valid after a naive /*…*/ removal must still be refused before any upload
printf '%s' '{"a":"/* oops","bogus" ,,, "b":"*/","c":1}' > "$BF/fake-valid.json"
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$BF/fake-valid.json" >"$O" 2>"$E" || rc=$?
assert T18-from-guard-json-aware 2 "$rc" "$E" "error=from_file_invalid_json"

# T18b (pin): a genuinely banner-commented body is still accepted by that guard
# (FAKE_BODY_FILE = the same body, so the read-back verify sees what was written)
printf '%s' '/* auto-generated */
{"current":{"a":1}}' > "$BF/bannered.json"
rc=0; FAKE_BODY_FILE="$BF/bannered.json" "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$BF/bannered.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":"upserted"' "$O"; then ok; else bad T18b-banner-accepted "rc=$rc err=$(head -c 150 "$E" | tr '\n' ' ')"; fi

# --- toml scalar extraction (bug): single-quoted / bare / commented values ----------------
TT="$TMP/tjtoml"; mkdir -p "$TT"
# T19: a single-quoted store= used to reach the CLI as `store = 'x'` (whole line)
printf "[environments.development]\nstore = 'acme-dev'\npassword = 'shptka_fixture1234'\n" > "$TT/single.toml"
rc=0; L="$TMP/tjl19"; : > "$L"
TOML_PATH="$TT/single.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store acme-dev\.myshopify\.com ' "$L"; then ok
else bad T19-toml-single-quoted-store "rc=$rc log=$(tr '\n' ';' < "$L") err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# T20: the same line shape for password= used to export the whole line as the Theme Access token,
# which also skipped the shp*_ fallback
if grep -q 'token=shptka_fixture1234$' "$L"; then ok; else bad T20-toml-single-quoted-token "log=$(tr '\n' ';' < "$L")"; fi

# T21: a bare value with a trailing comment
printf '[environments.development]\nstore = acme-bare.myshopify.com   # legacy\npassword = "shptka_fixture1234"\n' > "$TT/bare.toml"
rc=0; L="$TMP/tjl21"; : > "$L"
TOML_PATH="$TT/bare.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store acme-bare\.myshopify\.com ' "$L"; then ok
else bad T21-toml-bare-store "rc=$rc log=$(tr '\n' ';' < "$L")"; fi

# T22 (bug): a store value that cannot be a shop handle fails loudly instead of being handed
# to the CLI (a garbage --store is an opaque CLI error at best, the wrong store at worst)
printf '[environments.development]\nstore = acme dev\npassword = "shptka_fixture1234"\n' > "$TT/broken.toml"
rc=0; L="$TMP/tjl22"; : > "$L"
TOML_PATH="$TT/broken.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T22-bad-store-refused 2 "$rc" "$E" "error=invalid_store"
if [ ! -s "$L" ]; then ok; else bad T22b-no-cli-call "the CLI ran with a garbage store :: $(tr '\n' ';' < "$L")"; fi

# --- multi-environment toml: one block supplies the store AND the token -------------------
# `--env` here names the DOTENV file, not a toml block, so the selector is $SHOPIFY_FLAG_ENVIRONMENT
# (what `shopify theme dev -e` reads) with the same dev/development/top-level default as the pin.
# A file-ordered read handed the CLI one environment's store with another's token — and a Theme
# Access token is minted per store, so that is a 401 at best and the wrong store at worst.
printf '[environments.production]\nstore = "store-a"\npassword = "shptka_prodAAA"\n\n[environments.dev]\nstore = "store-b"\npassword = "shptka_devBBB"\n' > "$TT/two.toml"
rc=0; L="$TMP/tjl60"; : > "$L"
TOML_PATH="$TT/two.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store store-b\.myshopify\.com ' "$L" \
   && grep -q '^token=shptka_devBBB$' "$L" && ! grep -q 'shptka_prodAAA' "$L"; then ok
else bad T60-toml-block-store-and-token "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T60b: $SHOPIFY_FLAG_ENVIRONMENT picks the other block, store and token together
rc=0; L="$TMP/tjl60b"; : > "$L"
TOML_PATH="$TT/two.toml" SHOPIFY_FLAG_ENVIRONMENT=production TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store store-a\.myshopify\.com ' "$L" \
   && grep -q '^token=shptka_prodAAA$' "$L" && ! grep -q 'shptka_devBBB' "$L"; then ok
else bad T60b-flag-environment "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T60c (blocker): blocks naming different stores and none of them dev/development — refused before
# the CLI runs, with the escape hatches spelled out (this script's --env is not one of them)
printf '[environments.production]\nstore = "store-a"\npassword = "shptka_prodAAA"\n\n[environments.staging]\nstore = "store-c"\npassword = "shptka_stgCCC"\n' > "$TT/diff.toml"
rc=0; L="$TMP/tjl60c"; : > "$L"
TOML_PATH="$TT/diff.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T60c-tj-ambiguous-env 2 "$rc" "$E" "error=ambiguous_env envs=production staging"
if [ ! -s "$L" ] && grep -q 'SHOPIFY_FLAG_ENVIRONMENT=<name>' "$E"; then ok
else bad T60d-tj-ambiguous-no-cli "the CLI ran, or the hint named no selector :: $(tr '\n' ';' < "$L") $(head -c 200 "$E" | tr '\n' ' ')"; fi

# T60e (bug): `pass --store` is the first escape hatch the refusal names, so it has to WORK — a
# store the run is already fixed on answers the question the ambiguity was about, and the token
# then comes from the block naming THAT store (never a borrowed one)
rc=0; L="$TMP/tjl60e"; : > "$L"
TOML_PATH="$TT/diff.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store store-a >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store store-a\.myshopify\.com ' "$L" \
   && grep -q '^token=shptka_prodAAA$' "$L" && ! grep -q 'shptka_stgCCC' "$L"; then ok
else bad T60e-store-flag-settles-block "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# T60f: …and only when a block actually names it — a --store no block carries leaves the token
# question open, so the refusal stands and nothing is invoked with a borrowed token
rc=0; L="$TMP/tjl60f"; : > "$L"
TOML_PATH="$TT/diff.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store store-zzz >"$O" 2>"$E" || rc=$?
assert T60f-tj-unknown-store-still-refused 2 "$rc" "$E" "error=ambiguous_env"
if [ ! -s "$L" ]; then ok; else bad T60f2-tj-unknown-store-no-cli "the CLI ran with a borrowed token :: $(tr '\n' ';' < "$L")"; fi

# T60h (bug): on the auto engine cli_token_ready is a PROBE — "is there a theme token to fall back
# on?" — and an unresolvable block is "no", never a reason to abort. Aborting there replaced the
# gql engine's own diagnosis (the credential lacks the theme scopes) with an unrelated config line.
rc=0; L="$TMP/tjl60h"; : > "$L"
TOML_PATH="$TT/diff.toml" FAKE_RUNNER_MODE=denied TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'read_themes/write_themes' "$E" \
   && ! grep -q 'ambiguous_env' "$E" && [ ! -s "$L" ]; then ok
else bad T60h-probe-keeps-gql-diagnosis "rc=$rc err=$(head -c 220 "$E" | tr '\n' ' ')"; fi

# T60i: and with the store fixed, that same probe answers YES — the fallback runs against store-a
# with store-a's own token, exactly as it does on a single-environment toml
rc=0; L="$TMP/tjl60i"; : > "$L"
TOML_PATH="$TT/diff.toml" FAKE_RUNNER_MODE=nocreds TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --store store-a >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'note=gql engine unavailable' "$E" \
   && grep -q 'argv=theme list --store store-a\.myshopify\.com ' "$L" \
   && grep -q '^token=shptka_prodAAA$' "$L" && ! grep -q 'shptka_stgCCC' "$L"; then ok
else bad T60i-probe-falls-back-with-store "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 220 "$E" | tr '\n' ' ')"; fi

# T60g (drift guard): the block resolver has ONE home for the same reason the scalar reader does —
# a second copy is two scripts free to disagree about which store a toml resolves to
if [ "$(grep -cE '^toml_(resolve_env|env_pick_by_store)\(\) \{' "$COMMON")" -eq 2 ] \
   && [ "$(cat "$TJ" "$CPT" "$GQL" "$WTT" "$STL" | grep -cE '^toml_(resolve_env|env_pick_by_store)\(\) \{')" -eq 0 ]; then ok
else bad T60g-block-resolver-single-home "a block resolver is defined outside _shopify-common.sh (or missing from it)"; fi

# --- envelope status pass (F7 pin): one jq pass, identical messages and ORDER --------------
# T23: theme missing
rc=0; FAKE_GET_MODE=notheme "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T23-theme-not-found 5 "$rc" "$E" "error=theme_not_found theme=gid://shopify/OnlineStoreTheme/2"

# T24: file userErrors win over the missing body, and the compact array is echoed verbatim
rc=0; FAKE_GET_MODE=ue "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T24-file-user-errors 5 "$rc" "$E" "error=file_user_errors file=templates/product.json"
if grep -qF 'file=templates/product.json [{"filename":"templates/product.json","code":"NOT_FOUND"}]' "$E"; then ok
else bad T24b-ue-array-verbatim "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# T25: no text body
rc=0; FAKE_GET_MODE=nobody "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T25-no-text-body 5 "$rc" "$E" "error=file_not_found_or_not_text file=templates/product.json theme=gid://shopify/OnlineStoreTheme/2"

# T26 (pin): a VALID but non-object envelope is not a json error — the errors probe cannot
# apply to it and the shape check reports theme_not_found (pre-existing behavior). The merged
# probe short-circuits on the type instead of letting jq print a raw diagnostic first.
rc=0; FAKE_RUNNER_MODE=array "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T26-non-object-envelope 5 "$rc" "$E" "error=theme_not_found"
if ! grep -q 'jq: error' "$E"; then ok; else bad T26b-no-jq-noise "err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T26c (pin): a scalar envelope takes the same fall-through
rc=0; FAKE_RUNNER_MODE=scalar "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T26c-scalar-envelope 5 "$rc" "$E" "error=theme_not_found"

# T26e (pin): a response that PARSES but yields no value at all is not non_json_response —
# the merged probe keys "not JSON" on jq's exit status, not on its (absent) output
rc=0; FAKE_RUNNER_MODE=empty "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T26e-empty-envelope 5 "$rc" "$E" "error=theme_not_found"
if ! grep -q 'error=non_json_response' "$E"; then ok; else bad T26f-empty-not-nonjson "err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T27 (pin): the errors check must stay ABLE to hand control back — an ACCESS_DENIED envelope
# in auto mode falls back to themecli, it does not exit
rc=0; M27="$TMP/tj27"; TJ_CLI_MARKER="$M27" FAKE_RUNNER_MODE=denied SHOPIFY_CLI_THEME_TOKEN=fake \
  PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" themes --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$M27" ] && grep -q 'lacks read_themes' "$E"; then ok
else bad T27-denied-fallback "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T27b (pin): the same envelope with no Theme Access token available reports the scope hint
rc=0; FAKE_RUNNER_MODE=denied "$BASH_BIN" "$TJDIR/theme-json.sh" themes >"$O" 2>"$E" || rc=$?
assert T27b-denied-no-token 5 "$rc" "$E" "error=gql_errors"
if grep -q 'hint=the credential lacks read_themes' "$E"; then ok; else bad T27c-scope-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# T28 (bug): the merged status pass prints one line PER DOCUMENT, so a response carrying two
# envelopes is not one envelope — every check downstream would read the first document's answer
# glued to the rest, including `set`'s live-theme refusal (`.data.theme.role` stops matching MAIN)
rc=0; FAKE_RUNNER_MODE=twodocs "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T28-multi-document 5 "$rc" "$E" "error=non_json_response"
rc=0; M28="$TMP/tj28"; TJ_CLI_MARKER="$M28" FAKE_RUNNER_MODE=twodocs FAKE_ROLE=MAIN \
  PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && [ ! -f "$M28" ]; then ok
else bad T28b-multi-document-no-write "rc=$rc cli-invoked=$([ -f "$M28" ] && echo yes || echo no)"; fi

# T29 (contract): theme-json decides its themecli fallback by grepping the runner's stderr for
# `error=no_admin_token`. The runner's OTHER credential refusal (a token that cannot be one) must
# stay a hard stop — renaming it to no_admin_token would silently swap engines on a typo'd token.
rc=0; M29="$TMP/tj29"; TJ_CLI_MARKER="$M29" FAKE_RUNNER_MODE=badtoken SHOPIFY_CLI_THEME_TOKEN=fake \
  PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" themes --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && [ ! -f "$M29" ] && grep -q 'error=invalid_admin_token' "$E"; then ok
else bad T29-invalid-token-no-cli-fallback "rc=$rc cli-invoked=$([ -f "$M29" ] && echo yes || echo no) err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T30 (bug): `shopify --store` documents the https:// URL form as valid — it is normalized, not
# refused, and the CLI sees the bare domain
rc=0; L="$TMP/tjl30"; : > "$L"
TOML_PATH="$TT/single.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store "https://acme-dev.myshopify.com" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store acme-dev\.myshopify\.com ' "$L"; then ok
else bad T30-store-url-form "rc=$rc log=$(tr '\n' ';' < "$L") err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# T31 (drift guard): the toml scalar reader has ONE home — a private copy in any of the three theme
# scripts would let them disagree about which store/theme/token a toml resolves to, which is the
# class of bug the shared reader fixes
if [ "$(grep -c '^toml_value() {' "$COMMON")" -eq 1 ] \
   && [ "$(cat "$TJ" "$CPT" "$GQL" "$WTT" "$STL" | grep -c '^toml_value() {')" -eq 0 ]; then ok
else bad T31-toml-reader-single-home "toml_value() is defined outside _shopify-common.sh (or missing from it)"; fi
# T31b: the three theme scripts source the lib from their own dir; worktree-theme.sh shares nothing
# with it and stays lib-free — the siblings it touches are run as subprocesses (T31f)
if grep -q '^\. "\$SCRIPT_DIR/_shopify-common\.sh"$' "$TJ" && grep -q '^\. "\$SCRIPT_DIR/_shopify-common\.sh"$' "$CPT" \
   && grep -q '^\. "\$SCRIPT_DIR/_shopify-common\.sh"$' "$GQL" && ! grep -q '_shopify-common' "$WTT"; then ok
else bad T31b-common-lib-sourced "expected cpt/tj/gql to source _shopify-common.sh and worktree-theme.sh not to"; fi
# T31c: the sourcing is real, not vacuous — a copy without the lib beside it stops with its own
# error= line (exit 2 on the stderr scripts) before any engine runs
LONE="$TMP/lone"; mkdir -p "$LONE"; cp "$TJ" "$LONE/theme-json.sh"; cp "$GQL" "$LONE/shopify-admin-gql.sh"
rc=0; "$BASH_BIN" "$LONE/theme-json.sh" themes >"$O" 2>"$E" || rc=$?
assert T31c-tj-common-lib-missing 2 "$rc" "$E" "error=common_lib_not_found path=$LONE/_shopify-common.sh"
rc=0; "$BASH_BIN" "$LONE/shopify-admin-gql.sh" --query "$TJDIR/theme-json.sh" >"$O" 2>"$E" || rc=$?
assert T31d-gql-common-lib-missing 2 "$rc" "$E" "error=common_lib_not_found path=$LONE/_shopify-common.sh"
# T31e (drift guard): the `# fe:superseded` / `# fe:session-theme` grammar has ONE home — a
# second copy of the strings, or of either toml rewriter, is two writers free to disagree
if [ "$(grep -lE 'fe:(superseded|session-theme)' "$ROOT"/plugins/fe/scripts/*.sh | wc -l | tr -d ' ')" -eq 1 ] \
   && grep -qE 'fe:(superseded|session-theme)' "$STL" \
   && [ "$(grep -c '^pin_toml() {' "$STL")" -eq 1 ] && [ "$(grep -c '^unpin_toml() {' "$STL")" -eq 1 ] \
   && [ "$(grep -c '^shared_dev_theme_ids() {' "$STL")" -eq 1 ] \
   && [ "$(cat "$CPT" "$WTT" "$TJ" "$GQL" "$COMMON" | grep -cE '^(un)?pin_toml\(\) \{|^shared_dev_theme_ids\(\) \{')" -eq 0 ]; then ok
else bad T31e-marker-grammar-single-home "the pin/un-pin marker grammar is written in more than one script"; fi
# T31f: and both callers really reach that home — cpt sources it, worktree-theme.sh runs it
if grep -q '^\. "\$SCRIPT_DIR/session-theme\.sh"$' "$CPT" && grep -q 'bash "\$SESSION_LIB" unpin' "$WTT"; then ok
else bad T31f-session-lib-wired "expected cpt to source session-theme.sh and worktree-theme.sh to run it"; fi

# T32 (pin): --strip-comments removes bytes and appends none — the stripped body is the base a jq
# edit and then `set --from` upload, so a trailing newline would be a byte the theme did not have
printf '%s' '/* b */{"current":{"a":1}}' > "$BF/nonl.json"
rc=0; FAKE_BODY_FILE="$BF/nonl.json" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file config/settings_data.json --strip-comments --out "$BF/nonl.out" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$BF/nonl.out")" = '{"current":{"a":1}}' ] \
   && [ "$(wc -c < "$BF/nonl.out" | tr -d ' ')" -eq 19 ]; then ok
else bad T32-strip-appends-nothing "rc=$rc bytes=$(wc -c < "$BF/nonl.out" | tr -d ' ') body=$(cat "$BF/nonl.out")"; fi

# T33 (bug): a toml that EXISTS but cannot be opened (mode 000 — a shared checkout, another uid)
# degrades to error=no_store like an absent file, never a bare awk error with no error= line —
# the `|| true` on the toml_value call site is what keeps set -euo pipefail out of it
UT33="$TMP/unreadable-t.toml"; printf 'store = "acme-dev"\n' > "$UT33"; chmod 000 "$UT33"
# The themecli engine probes `command -v shopify` before it ever reads the toml, so the case
# needs a CLI on PATH to reach the read at all; the stub must never actually run — the no-store
# refusal comes first — so it exits 99 to fail the case loudly if it ever does.
T33SHIM="$TMP/t33-shim"; mkdir -p "$T33SHIM"
printf '#!/bin/sh\nexit 99\n' > "$T33SHIM/shopify"; chmod +x "$T33SHIM/shopify"
rc=0; TOML_PATH="$UT33" PATH="$T33SHIM:$PATH" "$BASH_BIN" "$TJ" themes --engine themecli >"$O" 2>"$E" || rc=$?
chmod 644 "$UT33"
if [ "$rc" -eq 2 ] && grep -q 'error=no_store' "$E" && ! grep -qi "awk: can't open" "$E"; then ok
else bad T33-unreadable-toml-no-store "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T61 (bug): the Bash tool's cwd persists, so a run started inside `.claude/tasks/<id>/tmp` looked
# for ./shopify.theme.toml there and died `error=no_store`. With no TOML_PATH the nearest toml up
# to the checkout root (the first `.git` above the cwd) is the one read.
T61="$TMP/t61"; mkdir -p "$T61/repo/.claude/tasks/ABC-1/tmp" "$T61/nogit/.claude/tasks/ABC-1/tmp"
git -C "$T61/repo" init -q 2>/dev/null
printf '[environments.development]\nstore = "acme-root"\npassword = "shptka_fixture1234"\n' > "$T61/repo/shopify.theme.toml"
cp "$T61/repo/shopify.theme.toml" "$T61/nogit/shopify.theme.toml"
rc=0; L="$TMP/tjl61"; : > "$L"
(cd "$T61/repo/.claude/tasks/ABC-1/tmp" && TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store acme-root\.myshopify\.com ' "$L"; then ok
else bad T61-toml-from-task-subdir "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# T61b: an explicit TOML_PATH still wins over the walk
rc=0; L="$TMP/tjl61b"; : > "$L"
(cd "$T61/repo/.claude/tasks/ABC-1/tmp" && TOML_PATH="$TT/bare.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store acme-bare\.myshopify\.com ' "$L"; then ok
else bad T61b-toml-path-wins "rc=$rc log=$(grep -v token "$L" | tr '\n' ';')"; fi
# T61c: outside any checkout nothing is walked — the cwd-relative lookup and its refusal, which now
# names the absolute path it tried and the two ways out
rc=0; L="$TMP/tjl61c"; : > "$L"
(cd "$T61/nogit/.claude/tasks/ABC-1/tmp" && TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 2 ] && grep -q 'error=no_store' "$E" && [ ! -s "$L" ] \
   && grep -q "looked for $(cd "$T61/nogit/.claude/tasks/ABC-1/tmp" && pwd)/shopify.theme.toml" "$E" \
   && grep -q 'run from the project root or set TOML_PATH' "$E"; then ok
else bad T61c-no-git-unchanged "rc=$rc err=$(head -c 200 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# T61d: in a git worktree whose `.claude/tasks` is a symlink into the MAIN checkout (base's worktree-setup.sh),
# `git rev-parse --show-toplevel` from there answers the MAIN checkout — the other store config. The
# walk is over the logical cwd, so it stays in the worktree.
mkdir -p "$T61/main/.claude/tasks/ABC-1/tmp" "$T61/wt/.claude"
git -C "$T61/main" init -q 2>/dev/null
printf '[environments.development]\nstore = "acme-main"\npassword = "shptka_fixture1234"\n' > "$T61/main/shopify.theme.toml"
printf '[environments.development]\nstore = "acme-wt"\npassword = "shptka_fixture1234"\n' > "$T61/wt/shopify.theme.toml"
printf 'gitdir: %s/main/.git/worktrees/wt\n' "$T61" > "$T61/wt/.git"
ln -s "$T61/main/.claude/tasks" "$T61/wt/.claude/tasks"
rc=0; L="$TMP/tjl61d"; : > "$L"
(cd "$T61/wt/.claude/tasks/ABC-1/tmp" && TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store acme-wt\.myshopify\.com ' "$L"; then ok
else bad T61d-worktree-stays-in-worktree "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# T61e/T61f: the Bash tool persists the PHYSICAL cwd, so `cd .claude/tasks/ABC-1` in that worktree
# lands in main's workspace — a walk from there reads main's toml, the other store. With linked
# worktrees under main/.git/worktrees the walk picks nothing and says why; without them it walks.
T61M="$(cd "$T61/main/.claude/tasks/ABC-1" && pwd -P)"
rc=0; L="$TMP/tjl61f"; : > "$L"
(cd "$T61M" && TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=.*--store acme-main\.myshopify\.com ' "$L" && ! grep -q toml_walk_skipped "$E"; then ok
else bad T61f-no-linked-worktrees-walks "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
mkdir -p "$T61/main/.git/worktrees/wt"
rc=0; L="$TMP/tjl61e"; : > "$L"
(cd "$T61M" && TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 2 ] && grep -q 'error=no_store' "$E" && [ ! -s "$L" ] \
   && [ "$(grep -c '^note=toml_walk_skipped dir=' "$E")" -eq 1 ] && ! grep -q acme-main "$O" "$E"; then ok
else bad T61e-linked-worktrees-skip-walk "rc=$rc err=$(head -c 240 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# T61g: the auto engine also runs the REAL gql runner, which inherits theme-json's pick — ONE note
T61G="$TMP/tj61g"; mkdir -p "$T61G"; cp "$TJ" "$COMMON" "$GQL" "$T61G/"
rc=0; L="$TMP/tjl61g"; : > "$L"
(cd "$T61M" && TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" "$BASH_BIN" "$T61G/theme-json.sh" themes) >"$O" 2>"$E" || rc=$?
if [ "$rc" -ne 0 ] && [ "$(grep -c '^note=toml_walk_skipped dir=' "$E")" -eq 1 ] && ! grep -q acme-main "$O" "$E"; then ok
else bad T61g-auto-engine-one-note "rc=$rc err=$(head -c 320 "$E" | tr '\n' ' ')"; fi

# --- `set` read-back verify: Shopify keeps the PREVIOUS content for payloads it rejects
# server-side while the write reports success — push exit 0, no userErrors. Every case
# below drives that divergence through the stubs; the themecli set runs with --engine themecli so
# the gql stub is out of the picture. FE_THEME_JSON_VERIFY_WAIT=0 keeps every retrying case from
# paying the pause before the second read-back (2 s each at the default) — T47 is the one row
# that pays it, because it is the row about the fallback.
export FE_THEME_JSON_VERIFY_WAIT=0
TV="$TMP/tjverify"; mkdir -p "$TV"
printf '%s' '{"sections":{"main":{"settings":{"test_parent":"{{ product.metafields.a.b.value }}"}}}}' > "$TV/new.json"
printf '%s' '{"sections":{"main":{"settings":{"test_parent":"old"}}}}' > "$TV/old.json"
tj_set_cli() { # tj_set_cli <from> — themecli `set`, caller sets the TJ_PULL_* fixture vars
  SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
    "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
    --theme 2 --file templates/product.json --from "$1"
}

# T34: the pull-back returns exactly what was pushed → the existing success line, now carrying
# verified=true (TJ_PUSH_SAVE→TJ_PULL_BODY makes the stub a real round-trip, not a fixture echo)
rc=0; TJ_PUSH_SAVE="$TV/pushed.json" TJ_PULL_BODY="$TV/pushed.json" \
  tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":"upserted"' "$O" && grep -q '"verified":"true"' "$O" \
   && cmp -s "$TV/pushed.json" "$TV/new.json"; then ok
else bad T34-cli-verified "rc=$rc out=$(head -c 160 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T35 (bug): the theme still serves the old content on BOTH attempts — the false ok=upserted this
# whole section exists for. The error line is stdout (the caller's channel), the fix hint stderr,
# and the two known triggers are named — including the canonical `{{ ….value }}` form.
rc=0; C35="$TMP/tj35-pulls"; : > "$C35"
TJ_PULL_BODY="$TV/old.json" TJ_PULL_COUNT="$C35" tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied engine=themecli theme=2 file=templates/product.json' "$O" \
   && ! grep -q 'ok":"upserted' "$O"; then ok
else bad T35-cli-not-applied "rc=$rc out=$(head -c 200 "$O")"; fi
if grep -qF '.value' "$E" && grep -q 'hint=' "$E" && grep -qi 'previous content' "$E"; then ok
else bad T35b-hint-names-triggers "err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T35d (bug): the hint may not ASSERT the pre-image — nothing is read before the write, so
# "the old content is still in place" is a claim the script cannot make, and a caller that
# believes it skips the restore step on a theme that may well have changed.
if grep -q 'get --theme 2 --file templates/product.json' "$E" \
   && ! grep -qi 'old content is still in place' "$E"; then ok
else bad T35d-hint-no-preimage-claim "err=$(head -c 400 "$E" | tr '\n' ' ')"; fi
if [ "$(cat "$C35")" = 3 ]; then ok; else bad T35c-retried-twice "pulls=$(cat "$C35") want 3"; fi
# T35e: the verdict says WHAT differs — leaf key paths of the normalized pair on stderr, ahead of
# the hint, never a value and never the token
rc=0; SHOPIFY_CLI_THEME_TOKEN=shptka_verifydiff9876 TJ_PULL_BODY="$TV/old.json" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file templates/product.json --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && [ "$(wc -l < "$O" | tr -d ' ')" -eq 2 ] \
   && grep -qx 'note=verify_diff only_in_payload=- only_in_theme=- changed=sections.main.settings.test_parent diff_lines=[0-9]*' "$E" \
   && [ "$(grep -n '^note=verify_diff' "$E" | cut -d: -f1)" -lt "$(grep -n '^hint=' "$E" | cut -d: -f1)" ] \
   && ! grep -q 'shptka_verifydiff9876' "$E" \
   && ! grep '^note=verify_diff' "$E" | grep -qe 'old' -e 'metafields'; then ok
else bad T35e-verify-diff-keys "rc=$rc out=$(head -c 160 "$O") err=$(grep -v shptka "$E" | head -c 300 | tr '\n' ' ')"; fi
# T35j: an agent reading only `| tail -1` of stdout still gets what differed, and that a later
# `get` showing the payload means propagation lag — stderr is lost on that path
if [ "$(head -1 "$O")" = 'error=not_applied engine=themecli theme=2 file=templates/product.json' ] \
   && tail -1 "$O" | grep -q '^note=verify_diff only_in_payload=- only_in_theme=- changed=sections.main.settings.test_parent diff_lines=[0-9]* (after 3 reads; a later `get` that shows the payload means propagation lag, not a dropped write)$'; then ok
else bad T35j-verify-diff-on-stdout "out=$(tr '\n' ';' < "$O" | head -c 400)"; fi
# T35f: each key list caps at 8 plus a `+N_more` count — a whole settings_data.json that did not
# land must not flood the caller's context
printf '{"sections":{"main":{"settings":{%s}}}}' \
  "$(for i in 0 1 2 3 4 5 6 7 8 9 10 11; do printf '"k%02d":"v",' "$i"; done | sed 's/,$//')" > "$TV/many.json"
printf '%s' '{"sections":{"main":{"type":"main"}}}' > "$TV/few.json"
rc=0; TJ_PULL_BODY="$TV/few.json" tj_set_cli "$TV/many.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] \
   && grep -qx 'note=verify_diff only_in_payload=sections.main.settings.k00,sections.main.settings.k01,sections.main.settings.k02,sections.main.settings.k03,sections.main.settings.k04,sections.main.settings.k05,sections.main.settings.k06,sections.main.settings.k07,+4_more only_in_theme=sections.main.settings,sections.main.type changed=- diff_lines=[0-9]*' "$E"; then ok
else bad T35f-verify-diff-capped "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi
# T35g: the payload's extra keys are the ONLY difference (a setting the section schema dropped) —
# the rest landed, so the hint names the dropped keys instead of claiming nothing is served; still
# not_applied + exit 6, since the theme diverged from the payload
printf '%s' '{"sections":{"main":{"type":"main","settings":{"a":"1","aspect_ratio":"square"}}}}' > "$TV/stale-key.json"
printf '%s' '{"sections":{"main":{"type":"main","settings":{"a":"1"}}}}' > "$TV/stale-key-served.json"
rc=0; TJ_PULL_BODY="$TV/stale-key-served.json" tj_set_cli "$TV/stale-key.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied engine=themecli theme=2 file=templates/product.json' "$O" \
   && grep -qxF 'hint=applied except 1 key(s) Shopify dropped (sections.main.settings.aspect_ratio) — a setting the section schema no longer has, or an unsupported attribute; the rest of the payload is live. Remove them from the payload to make the write clean. If these keys ARE the change you meant to make, the whole write was refused instead — check the two known triggers: a schema-unsupported attribute, and a dynamic source without '\''{{ ….value }}'\''.' "$E" \
   && ! grep -q 'does NOT serve' "$E"; then ok
else bad T35g-dropped-keys-hint "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi
# T35h: the count covers the keys folded into `+N_more`, not just the 8 listed
printf '%s' '{"sections":{"main":{"settings":{"k00":"v"}}}}' > "$TV/one.json"
rc=0; TJ_PULL_BODY="$TV/one.json" tj_set_cli "$TV/many.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q '^hint=applied except 11 key(s) Shopify dropped (sections.main.settings.k01,.*,+3_more) — ' "$E"; then ok
else bad T35h-dropped-keys-count "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi
# T35i: any other mix keeps the general hint — a theme-only key means the write did not simply drop
rc=0; TJ_PULL_BODY="$TV/few.json" tj_set_cli "$TV/many.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'does NOT serve the payload' "$E" && ! grep -q 'applied except' "$E"; then ok
else bad T35i-mixed-diff-general-hint "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi

# T36b (race guard): the CDN can serve the old copy for longer than one pause — the first TWO
# pull-backs are stale, the third sees the payload, and the set succeeds
rc=0; C36b="$TMP/tj36b-pulls"; : > "$C36b"; S36b="$TMP/tj36b-stale"; mkdir -p "$S36b"
cat > "$S36b/shopify" <<'W'
#!/usr/bin/env bash
# the TJSHIM CLI, except that pulls 1 and 2 serve TJ_STALE_BODY
case "$*" in *"theme pull"*)
  n=$(( $(cat "$TJ_PULL_COUNT" 2>/dev/null || echo 0) + 1 ))
  if [ "$n" -le 2 ]; then
    printf '%s' "$n" > "$TJ_PULL_COUNT"
    path=""; only=""; prev=""
    for a in "$@"; do case "$prev" in --path) path="$a" ;; --only) only="$a" ;; esac; prev="$a"; done
    mkdir -p "$path/$(dirname "$only")"; cp "$TJ_STALE_BODY" "$path/$only"; exit 0
  fi ;;
esac
exec "$TJSHIM_REAL" "$@"
W
chmod +x "$S36b/shopify"
TJ_STALE_BODY="$TV/old.json" TJ_PULL_BODY="$TV/new.json" TJ_PULL_COUNT="$C36b" TJSHIM_REAL="$TJSHIM/shopify" \
  SHOPIFY_CLI_THEME_TOKEN=fake PATH="$S36b:$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file templates/product.json --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O" && [ "$(cat "$C36b")" = 3 ]; then ok
else bad T36b-two-stale-reads-then-success "rc=$rc pulls=$(cat "$C36b") out=$(head -c 160 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# T36 (race guard): a read issued right after a write can still be served the old copy — the
# FIRST pull-back is stale, the retry sees the payload, and the set succeeds
rc=0; C36="$TMP/tj36-pulls"; : > "$C36"
TJ_PULL_BODY_1="$TV/old.json" TJ_PULL_BODY="$TV/new.json" TJ_PULL_COUNT="$C36" \
  tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O" && [ "$(cat "$C36")" = 2 ]; then ok
else bad T36-retry-then-success "rc=$rc pulls=$(cat "$C36") out=$(head -c 160 "$O")"; fi

# T37 (bug): Shopify re-stamps its /*…*/ banner and reserializes the JSON on every write, so a raw
# byte compare would report not_applied on every single successful set. Same content, different
# banner + key order + whitespace → verified.
printf '%s' '{"b":2,"a":{"y":1,"x":2}}' > "$TV/payload.json"
printf '%s' '/* This file is auto-generated — do not edit */
{
  "a": { "x": 2, "y": 1 },
  "b": 2
}' > "$TV/reserialized.json"
rc=0; TJ_PULL_BODY="$TV/reserialized.json" tj_set_cli "$TV/payload.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O" \
   && ! cmp -s "$TV/payload.json" "$TV/reserialized.json"; then ok
else bad T37-banner-keyorder-normalized "rc=$rc out=$(head -c 160 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T37b (bug): Shopify stores a block written without `settings` as `"settings": {}` — the write
# landed, and a not_applied here tells the caller to restore the snapshot over a good write
printf '%s' '{"sections":{"main":{"type":"main","settings":{"a":"1"},"blocks":{"eng":{"type":"engraving"}}}}}' > "$TV/blk.json"
printf '%s' '{"sections":{"main":{"type":"main","settings":{"a":"1"},"blocks":{"eng":{"type":"engraving","settings":{}}}}}}' > "$TV/blk-served.json"
rc=0; TJ_PULL_BODY="$TV/blk-served.json" tj_set_cli "$TV/blk.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O"; then ok
else bad T37b-block-default-settings "rc=$rc out=$(head -c 160 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T37c: the same default on a section
printf '%s' '{"sections":{"main":{"type":"main"}},"order":["main"]}' > "$TV/sec.json"
printf '%s' '{"sections":{"main":{"type":"main","settings":{}}},"order":["main"]}' > "$TV/sec-served.json"
rc=0; TJ_PULL_BODY="$TV/sec-served.json" tj_set_cli "$TV/sec.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O"; then ok
else bad T37c-section-default-settings "rc=$rc out=$(head -c 160 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T37d: settings_data.json carries its sections under `.current`
printf '%s' '{"current":{"colors":"x","sections":{"hdr":{"type":"header","blocks":{"b1":{"type":"link"}}}}},"presets":{}}' > "$TV/sd.json"
printf '%s' '{"current":{"colors":"x","sections":{"hdr":{"type":"header","settings":{},"blocks":{"b1":{"type":"link","settings":{}}}}}},"presets":{}}' > "$TV/sd-served.json"
rc=0; TJ_PULL_BODY="$TV/sd-served.json" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file config/settings_data.json --from "$TV/sd.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O"; then ok
else bad T37d-settings-data-default-settings "rc=$rc out=$(head -c 160 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T37f: theme blocks nest — the default reaches a block inside a block, and a settings_data preset
printf '%s' '{"sections":{"main":{"type":"main","settings":{},"blocks":{"g":{"type":"group","settings":{},"blocks":{"t":{"type":"text","blocks":{"u":{"type":"icon"}}}}}}}}}' > "$TV/nest.json"
printf '%s' '{"sections":{"main":{"type":"main","settings":{},"blocks":{"g":{"type":"group","settings":{},"blocks":{"t":{"type":"text","settings":{},"blocks":{"u":{"type":"icon","settings":{}}}}}}}}}}' > "$TV/nest-served.json"
rc=0; TJ_PULL_BODY="$TV/nest-served.json" tj_set_cli "$TV/nest.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O"; then ok
else bad T37f-nested-block-default-settings "rc=$rc out=$(head -c 160 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
printf '%s' '{"current":"Default","presets":{"Default":{"sections":{"hdr":{"type":"header","blocks":{"b1":{"type":"link"}}}}}}}' > "$TV/sdp.json"
printf '%s' '{"current":"Default","presets":{"Default":{"sections":{"hdr":{"type":"header","settings":{},"blocks":{"b1":{"type":"link","settings":{}}}}}}}}' > "$TV/sdp-served.json"
rc=0; TJ_PULL_BODY="$TV/sdp-served.json" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file config/settings_data.json --from "$TV/sdp.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O"; then ok
else bad T37f-presets-default-settings "rc=$rc out=$(head -c 160 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T37e (regression guard): only an absent `settings` is defaulted — a read-back missing a key the
# payload carries is still not_applied
printf '%s' '{"sections":{"main":{"type":"main","settings":{"a":"1"},"blocks":{"eng":{"type":"engraving","settings":{"label":"x"}}}}}}' > "$TV/blk-real.json"
rc=0; TJ_PULL_BODY="$TV/blk-served.json" tj_set_cli "$TV/blk-real.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied engine=themecli theme=2 file=templates/product.json' "$O" \
   && grep -q '^note=verify_diff only_in_payload=sections.main.blocks.eng.settings.label ' "$E"; then ok
else bad T37e-missing-key-still-not-applied "rc=$rc out=$(head -c 160 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi

# T38 (escape hatch): FE_THEME_JSON_VERIFY=0 does no read-back at all — the pull-back fixture is
# the stale content, which would otherwise fail the case, and no pull is recorded
rc=0; C38="$TMP/tj38-pulls"; : > "$C38"
FE_THEME_JSON_VERIFY=0 TJ_PULL_BODY="$TV/old.json" TJ_PULL_COUNT="$C38" \
  tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"skipped"' "$O" && [ ! -s "$C38" ]; then ok
else bad T38-verify-off "rc=$rc pulls=$(cat "$C38") out=$(head -c 160 "$O")"; fi

# T39 (bug): the push's --json envelope was captured and never read. An envelope reporting errors
# despite exit 0 fails before the read-back — nothing to verify, the file did not go up.
rc=0; C39="$TMP/tj39-pulls"; : > "$C39"
TJ_PUSH_JSON='{"errors":["templates/product.json: Invalid schema attribute"]}' \
  TJ_PULL_BODY="$TV/new.json" TJ_PULL_COUNT="$C39" tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
assert T39-push-json-errors 5 "$rc" "$E" "error=cli_push_reported_errors"
if [ ! -s "$C39" ] && [ ! -s "$O" ]; then ok
else bad T39b-no-readback-after-errors "pulls=$(cat "$C39") out=$(head -c 120 "$O")"; fi
# T39c: exiting before the read-back leaves the theme's state as unconfirmed as an exit 6 does —
# the caller gets the same `get` hint, or it learns nothing about where the theme now stands
if grep -q 'hint=.*get --theme 2 --file templates/product.json' "$E"; then ok
else bad T39c-errors-recovery-hint "err=$(head -c 300 "$E" | tr '\n' ' ')"; fi

# T39d (bug): the CLI's own words for a Shopify validation rejection (a block nested too deep) used to
# reach the read-back and come back as a verify verdict; the rejection is the verdict, exit 5, with
# the CLI's line as the reason and no read-back — whether the push exited 0 or not
cat > "$TV/rejected.txt" <<'TXT'
╭─ error ──────────────────────────────────────────────────────────────╮
│                                                                      │
│  The theme 'Dev' (#2) was pushed with errors                         │
│                                                                      │
│  templates/product.json                                              │
│  • Section 'main': block nesting depth exceeds the maximum of 8      │
│                                                                      │
╰──────────────────────────────────────────────────────────────────────╯
TXT
for prc in 0 1; do
  rc=0; C39d="$TMP/tj39d-pulls-$prc"; : > "$C39d"
  TJ_PUSH_STDERR="$TV/rejected.txt" TJ_PUSH_RC="$prc" TJ_PULL_BODY="$TV/old.json" TJ_PULL_COUNT="$C39d" \
    tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
  if [ "$rc" -eq 5 ] && grep -qx "error=upload_rejected theme=2 file=templates/product.json reason=Section 'main': block nesting depth exceeds the maximum of 8" "$E" \
     && grep -q '^hint=.*get --theme 2 --file templates/product.json' "$E" \
     && ! grep -q 'cli_push_failed\|verify_' "$E" && [ ! -s "$O" ] && [ ! -s "$C39d" ]; then ok
  else bad "T39d-upload-rejected[rc=$prc]" "rc=$rc pulls=$(cat "$C39d") out=$(head -c 160 "$O") err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
done
# T39e: the 4.x --json error envelope on stdout carries the rejection the same way
rc=0; TJ_PUSH_JSON='{"error":{"type":"abort","message":"templates/product.json: Invalid JSON schema: unexpected token"}}' TJ_PUSH_RC=1 \
  tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -qx 'error=upload_rejected theme=2 file=templates/product.json reason=templates/product.json: Invalid JSON schema: unexpected token' "$E"; then ok
else bad T39e-upload-rejected-json "rc=$rc err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T39f: a transport error that merely says "invalid"/"exceeds" is no rejection — on exit 0 the
# read-back decides, on exit 1 it is the push failure it always was
printf '%s\n' 'FetchError: invalid json response body at https://acme.myshopify.com/admin/api/2026-10/graphql.json reason: Unexpected end of JSON input' \
  'Error: Request timed out: the request exceeds the 30s limit' > "$TV/transport.txt"
rc=0; TJ_PUSH_STDERR="$TV/transport.txt" TJ_PUSH_RC=0 TJ_PUSH_SAVE="$TV/pushed-f.json" TJ_PULL_BODY="$TV/pushed-f.json" \
  tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
rc2=0; TJ_PUSH_STDERR="$TV/transport.txt" TJ_PUSH_RC=1 tj_set_cli "$TV/new.json" >/dev/null 2>"$E.2" || rc2=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O" && ! grep -q upload_rejected "$E" \
   && [ "$rc2" -eq 5 ] && grep -q '^error=cli_push_failed' "$E.2" && ! grep -q upload_rejected "$E.2"; then ok
else bad T39f-transport-not-rejection "rc=$rc/$rc2 out=$(head -c 160 "$O") err=$(head -c 300 "$E" "$E.2" | tr '\n' ' ')"; fi

# T35e (pin): a read-back that mismatched and then could not be read at all ends verify_read_failed —
# and the diff of the earlier, superseded read is never printed beside that verdict
rc=0; C35e="$TMP/tj35e-pulls"; : > "$C35e"
TJ_PULL_BODY_1="$TV/old.json" TJ_PULL_COUNT="$C35e" tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q '^error=verify_read_failed engine=themecli' "$O" && [ "$(cat "$C35e")" = 3 ] \
   && ! grep -q 'verify_diff' "$O" "$E" && ! grep -q 'not_applied' "$O"; then ok
else bad T35e-read-failed-no-diff "rc=$rc pulls=$(cat "$C35e") out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi

# T40: gql mirror of T34 — themeFilesUpsert returning no userErrors is not proof either, so the
# same read-back runs there (the stub's FeThemeFileGet answers with FAKE_BODY_FILE)
rc=0; FAKE_BODY_FILE="$TV/new.json" "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 \
  --file templates/product.json --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"engine":"gql"' "$O" && grep -q '"verified":"true"' "$O"; then ok
else bad T40-gql-verified "rc=$rc out=$(head -c 160 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# T41: gql mirror of T35 — read-back returns the old content, same contract with engine=gql
rc=0; FAKE_BODY_FILE="$TV/old.json" "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 \
  --file templates/product.json --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied engine=gql theme=gid://shopify/OnlineStoreTheme/2 file=templates/product.json' "$O" \
   && grep -qF '.value' "$E"; then ok
else bad T41-gql-not-applied "rc=$rc out=$(head -c 200 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
if grep -q '^note=verify_diff .*changed=sections.main.settings.test_parent diff_lines=' "$E"; then ok
else bad T41b-gql-verify-diff "err=$(head -c 300 "$E" | tr '\n' ' ')"; fi

# T42 (degradation): the normalizer needs perl to strip the banner, and the `set` json guard
# already degrades instead of refusing when perl is missing — the verify does the same, comparing
# raw bytes and saying so on stderr.
NOPERL="$TMP/noperl-bin"
path_without "$NOPERL" perl \
  jq mktemp cmp cat sed tr wc grep awk dirname mkdir head tail cp sleep rm touch bash
rc=0; SHOPIFY_CLI_THEME_TOKEN=fake TJ_PULL_BODY="$TV/new.json" PATH="$TJSHIM:$NOPERL" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file templates/product.json --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O" && grep -q 'note=verify_raw_compare' "$E"; then ok
else bad T42-no-perl-raw-compare "rc=$rc out=$(head -c 160 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# T43 (bug): the degradation above must not be fail-CLOSED. Shopify re-stamps the banner and
# reserializes on EVERY successful write, so on a perl-less host the raw compare differs for
# every real `set` — reporting that as not_applied + exit 6 would make the escape hatch
# (FE_THEME_JSON_VERIFY=0) the only way to work, restoring the very false success this exists
# to kill. A raw MISMATCH is `verified=unverified` + exit 0 instead, said on stderr.
rc=0; SHOPIFY_CLI_THEME_TOKEN=fake TJ_PULL_BODY="$TV/reserialized.json" PATH="$TJSHIM:$NOPERL" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file templates/product.json --from "$TV/payload.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":"upserted"' "$O" && grep -q '"verified":"unverified"' "$O" \
   && grep -q 'note=verify_unverified' "$E" && ! grep -q 'error=not_applied' "$O"; then ok
else bad T43-no-perl-mismatch-fails-open "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T43b: an unverified verdict is not a mismatch, so it carries no diff to judge by
if ! grep -q 'note=verify_diff' "$E"; then ok
else bad T43b-unverified-no-diff "err=$(head -c 240 "$E" | tr '\n' ' ')"; fi

# T44 (bug): the note was gated on `command -v perl` FAILING, so a perl that EXISTS but errors
# degraded to the same raw compare with an empty note channel — nothing pointing at the cause.
PERLFAIL="$TMP/perlfail-bin"; mkdir -p "$PERLFAIL"
printf '#!/bin/sh\nexit 9\n' > "$PERLFAIL/perl"; chmod +x "$PERLFAIL/perl"
rc=0; SHOPIFY_CLI_THEME_TOKEN=fake TJ_PULL_BODY="$TV/reserialized.json" PATH="$PERLFAIL:$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file templates/product.json --from "$TV/payload.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"unverified"' "$O" && grep -q 'note=verify_raw_compare' "$E"; then ok
else bad T44-broken-perl-notes-it "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi

# T45: a `set` on a NON-json file used to reach the raw-bytes half of the verify compare; the
# writable set is now the JSON content layer alone (T48 owns that gate), so the refusal is what
# this pair pins instead — including the one property the old case cared about, that a write which
# never reached the store cannot be reported as a landed one.
printf '%s' 'a{{ x }}b' > "$TV/snippet.liquid"
rc=0; M45="$TMP/tj45"; SHOPIFY_CLI_THEME_TOKEN=fake TJ_CLI_MARKER="$M45" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store test.myshopify.com \
  --theme 2 --file sections/x.liquid --from "$TV/snippet.liquid" >"$O" 2>"$E" || rc=$?
assert T45-liquid-set-refused 2 "$rc" "$E" "error=file_not_writable"
if [ ! -e "$M45" ] && ! grep -q 'verified' "$O"; then ok
else bad T45b-liquid-no-push "the theme CLI ran or a verdict was printed: out=$(head -c 200 "$O")"; fi

# T46 (bug): a gql read-back that fails on its own — Shopify throttling right after the
# committed mutation — used to exit 5 with `error=gql_errors` from INSIDE the read-back: output
# byte-identical to "the upsert failed", for a write that already went through. It is a read
# failure: error=verify_read_failed + exit 6, after the same retry.
rc=0; FAKE_GET_MODE=throttled "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 \
  --file templates/product.json --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=verify_read_failed engine=gql' "$O" \
   && ! grep -q 'error=gql_errors' "$O" && ! grep -q '"ok":"upserted"' "$O"; then ok
else bad T46-gql-readback-throttled "rc=$rc out=$(head -c 200 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# same for a non-JSON (5xx HTML) read-back body
rc=0; FAKE_GET_MODE=gethtml "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 \
  --file templates/product.json --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=verify_read_failed engine=gql' "$O"; then ok
else bad T46b-gql-readback-non-json "rc=$rc out=$(head -c 200 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# T46c (bug): the SAME transient 5xx on the first read-back and the payload on the retry — a run
# that ends verified + exit 0. The non-JSON branch used to print `error=non_json_response log=…`
# + 600 bytes of body BEFORE it looked at the soft-read flag, so a healthy `set` came back with an
# `error=` line on its stderr (byte-identical to a failed upsert) and a $TMPDIR log nobody reaps.
GT="$TMP/tj46c-tmp"; mkdir -p "$GT"; C46="$TMP/tj46c-gets"; : > "$C46"
rc=0; TMPDIR="$GT" FAKE_GET_MODE=gethtml1 FAKE_GET_COUNT="$C46" FAKE_BODY_FILE="$TV/new.json" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --theme 2 --file templates/product.json \
  --from "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O" && [ "$(cat "$C46")" = 2 ]; then ok
else bad T46c-gql-readback-retry "rc=$rc gets=$(cat "$C46") out=$(head -c 200 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
if ! grep -q 'error=' "$E"; then ok
else bad T46d-no-error-token "a verified run printed an error= line: $(head -c 240 "$E" | tr '\n' ' ')"; fi
if [ -z "$(ls -A "$GT" 2>/dev/null)" ]; then ok
else bad T46e-no-leaked-log "the soft read-back left files in TMPDIR: $(ls -A "$GT" | tr '\n' ' ')"; fi

# T47 (bug): the read-back BODY not parsing as JSON is not the same fact as "this host cannot
# normalize". The payload is validated as JSON before the upload, so a theme serving a non-JSON
# body is a theme not serving the payload — a mismatch, not a fail-open. It used to raise the
# same flag as a missing perl and come back `verified=unverified` + exit 0, i.e. the false
# success this whole section exists to kill, on a host that could have told the truth.
printf '%s' '<html><body>Shopify was unhappy</body></html>' > "$TV/garbled.json"
rc=0; TJ_PULL_BODY="$TV/garbled.json" tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied engine=themecli' "$O" \
   && grep -q 'note=verify_body_not_json' "$E" && ! grep -q '"verified":"unverified"' "$O"; then ok
else bad T47-body-not-json-is-mismatch "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
if grep -qx 'note=verify_diff diff_lines=[0-9][0-9]*' "$E" && ! grep -q 'Shopify was unhappy' "$E"; then ok
else bad T47e-body-not-json-diff-count "err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T47b (bug): and that verdict is per ATTEMPT. The flag was sticky for the whole run, so one
# garbled first read poisoned a clean, MATCHING second one into `unverified`.
rc=0; C47="$TMP/tj47-pulls"; : > "$C47"
TJ_PUSH_SAVE="$TV/pushed47.json" TJ_PULL_BODY_1="$TV/garbled.json" TJ_PULL_BODY="$TV/pushed47.json" \
  TJ_PULL_COUNT="$C47" tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"true"' "$O" && [ "$(cat "$C47")" = 2 ]; then ok
else bad T47b-garbled-then-clean "rc=$rc pulls=$(cat "$C47") out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T47c: an unusable FE_THEME_JSON_VERIFY_WAIT falls back to the default instead of handing
# `sleep` an argument it refuses — under `set -e` that would abort the verify mid-run. A `sleep`
# shim records the pauses (the default pair, 2 then 5) instead of paying them; its `1` lines are the
# themecli watchdog's ticks, not verify pauses.
TJS="$TMP/tj47-sleep"; mkdir -p "$TJS"
printf '#!/bin/sh\necho "$1" >> "%s"\n' "$TJS/sleeps" > "$TJS/sleep"; chmod +x "$TJS/sleep"
rc=0; : > "$TJS/sleeps"
FE_THEME_JSON_VERIFY_WAIT=soon TJ_PULL_BODY="$TV/old.json" PATH="$TJS:$PATH" tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied' "$O" && ! grep -qi 'sleep' "$E" \
   && [ "$(grep -vx 1 "$TJS/sleeps" | tr '\n' ' ')" = "2 5 " ]; then ok
else bad T47c-invalid-wait "rc=$rc sleeps=$(tr '\n' ';' < "$TJS/sleeps") out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T47d: `1.2.3` is the shape a bytes-only filter lets through — `sleep` still refuses it, and under
# `set -e` that aborted the verify AFTER the mutation had committed, stranding the caller with no
# verdict at all. It must fall back like any other unusable value.
rc=0; : > "$TJS/sleeps"
FE_THEME_JSON_VERIFY_WAIT=1.2.3 TJ_PULL_BODY="$TV/old.json" PATH="$TJS:$PATH" tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied' "$O" && ! grep -qi 'sleep' "$E" \
   && [ "$(grep -vx 1 "$TJS/sleeps" | tr '\n' ' ')" = "2 5 " ]; then ok
else bad T47d-multidot-wait "rc=$rc sleeps=$(tr '\n' ';' < "$TJS/sleeps") out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T47e: theme-json.sh itself fills its switches from the domaine env files, not just the reader
# (EV4 proves the reader). A `sleep` shim records the pause the retry asks for: the project
# layer's FE_THEME_JSON_VERIFY_WAIT reaches it, and a project-layer FE_THEME_JSON_VERIFY=0 does
# not (verify gates are global-file-only) — the global file's does.
TJE="$TMP/tj47e"; mkdir -p "$TJE/proj/.claude" "$TJE/proj/sub" "$TJE/shim" "$TJE/xdg/domaine"
printf '#!/bin/sh\necho "$1" >> "%s"\n' "$TJE/sleeps" > "$TJE/shim/sleep"; chmod +x "$TJE/shim/sleep"
printf 'FE_THEME_JSON_VERIFY_WAIT = 0.5\nFE_THEME_JSON_VERIFY=0\n' > "$TJE/proj/.claude/domaine.env"
rc=0; : > "$TJE/sleeps"; C47e="$TMP/tj47e-pulls"; : > "$C47e"
( unset FE_THEME_JSON_VERIFY_WAIT FE_THEME_JSON_VERIFY; cd "$TJE/proj/sub" \
  && PATH="$TJE/shim:$PATH" TJ_PULL_BODY="$TV/old.json" TJ_PULL_COUNT="$C47e" \
     tj_set_cli "$TV/new.json" ) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 6 ] && grep -q 'error=not_applied' "$O" && [ "$(grep -vx 1 "$TJE/sleeps" | tr '\n' ' ')" = "0.5 1.25 " ] \
   && [ "$(cat "$C47e")" = 3 ]; then ok
else bad T47e-project-env-wait "rc=$rc sleeps=$(tr '\n' ';' < "$TJE/sleeps") pulls=$(cat "$C47e") out=$(head -c 200 "$O")"; fi
printf 'FE_THEME_JSON_VERIFY=0\n' > "$TJE/xdg/domaine/env"
rc=0; : > "$C47e"
( unset FE_THEME_JSON_VERIFY_WAIT FE_THEME_JSON_VERIFY; cd "$TJE/proj/sub" \
  && XDG_CONFIG_HOME="$TJE/xdg" PATH="$TJE/shim:$PATH" TJ_PULL_BODY="$TV/old.json" TJ_PULL_COUNT="$C47e" \
     tj_set_cli "$TV/new.json" ) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"verified":"skipped"' "$O" && [ ! -s "$C47e" ]; then ok
else bad T47f-global-env-verify-off "rc=$rc pulls=$(cat "$C47e") out=$(head -c 200 "$O")"; fi
# T50 (bug): the themecli live guard used to compare the role against the exact lowercase `live`
# only; it now shares create-preview-theme.sh's rule (live|main, any case). No push reaches the CLI.
rc=0; L="$TMP/tjl50"; : > "$L"
TJ_CLI_LOG="$L" TJ_LIST_JSON='[{"id":2,"name":"Live","role":"live"}]' tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 4 ] && grep -q 'error=live_theme_write_refused' "$E" && ! grep -q 'argv=theme push' "$L"; then ok
else bad T50-cli-set-live-refused "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# T50b: the GraphQL enum spelling, upper-case
rc=0; L="$TMP/tjl50b"; : > "$L"
TJ_CLI_LOG="$L" TJ_LIST_JSON='[{"id":2,"name":"Live","role":"MAIN"}]' tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 4 ] && grep -q 'error=live_theme_write_refused' "$E" && ! grep -q 'argv=theme push' "$L"; then ok
else bad T50b-cli-set-main-refused "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# T50c: an id the listing does not carry is theme_not_found …
rc=0; TJ_LIST_JSON='[{"id":9,"name":"Other","role":"development"}]' tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
assert T50c-cli-set-not-listed 5 "$rc" "$E" "error=theme_not_found theme=2 (engine=themecli)"
# T50c2: the same listing spelled in the gid dialect is the SAME theme — the matcher these guards
# share compares the numeric tail, so a store whose `theme list --json` answers in gids does not
# read as a store with no themes at all
rc=0; L="$TMP/tjl50c2"; : > "$L"
TJ_CLI_LOG="$L" TJ_PUSH_SAVE="$TV/pushed50c2.json" TJ_PULL_BODY="$TV/pushed50c2.json" \
  TJ_LIST_JSON='[{"id":"gid://shopify/OnlineStoreTheme/2","name":"Dev","role":"development"}]' \
  tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'theme_not_found' "$E" && grep -q 'argv=theme push' "$L"; then ok
else bad T50c2-cli-set-gid-listing "rc=$rc out=$(head -c 160 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# T50d: … while a LISTED theme with no role is a list-shape drift — refused as unreadable, never
# "not found" and never waved through (a literal jq `null` used to pass the emptiness check)
rc=0; L="$TMP/tjl50d"; : > "$L"
TJ_CLI_LOG="$L" TJ_LIST_JSON='[{"id":2,"name":"Dev"}]' tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'error=live_role_unreadable theme=2 (engine=themecli)' "$E" && ! grep -q 'argv=theme push' "$L"; then ok
else bad T50d-cli-set-roleless "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# T51 (bug): a CLI upgrade banner before the listing JSON used to kill every themecli `themes` and
# `set` with cli_list_failed — the shared trim (the one create-preview-theme.sh always had) drops it
TJ_BANNER_LIST='Upgrade available: run `npm i -g @shopify/cli`
[{"id":2,"name":"Dev","role":"development"}]'
rc=0; TJ_LIST_JSON="$TJ_BANNER_LIST" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"name":"Dev"' "$O" && grep -q '"role":"DEVELOPMENT"' "$O"; then ok
else bad T51-cli-list-banner "rc=$rc out=$(head -c 160 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# T51b: the same banner on the `set` path — the role read still finds the theme and the write lands
rc=0; TJ_LIST_JSON="$TJ_BANNER_LIST" TJ_PUSH_SAVE="$TV/pushed51.json" TJ_PULL_BODY="$TV/pushed51.json" \
  tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":"upserted"' "$O" && grep -q '"verified":"true"' "$O"; then ok
else bad T51b-cli-list-banner-set "rc=$rc out=$(head -c 160 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# T51c: an EMPTY listing is a failed listing, not "no themes" — `jq empty` accepts no input, so
# without this gate a silent CLI read as theme_not_found by accident
rc=0; TJ_LIST_JSON=' ' SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
assert T51c-cli-list-empty 5 "$rc" "$E" "error=cli_list_failed"
rc=0; TJ_LIST_JSON=' ' tj_set_cli "$TV/new.json" >"$O" 2>"$E" || rc=$?
assert T51d-cli-list-empty-set 5 "$rc" "$E" "error=cli_list_failed"
# T51e: CLI 5.x wraps the listing as {"themes":[…]} (pretty-printed) — `themes` reads it like the bare array
TJ_WRAPPED_LIST='{
  "themes": [
    {"id": 2, "name": "Dev", "role": "development"},
    {"id": 3, "name": "Live", "role": "live"}
  ]
}'
rc=0; TJ_LIST_JSON="$TJ_WRAPPED_LIST" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(wc -l < "$O" | tr -d ' ')" = 2 ] \
   && grep -qx '{"id":"gid://shopify/OnlineStoreTheme/3","name":"Live","role":"MAIN"}' "$O" && ! grep -q '^jq' "$E"; then ok
else bad T51e-cli-list-wrapped "rc=$rc out=$(head -c 200 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
rc=0; TJ_LIST_JSON="$TJ_WRAPPED_LIST" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --role live --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = '{"id":"gid://shopify/OnlineStoreTheme/3","name":"Live","role":"MAIN"}' ]; then ok
else bad T51f-cli-list-wrapped-role-live "rc=$rc out=$(head -c 200 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# T51g: JSON of any other shape is a clean cli_list_failed (store + credential), never a raw jq error
for shape in '{"foo":1}' '{"themes":null}' '[1]'; do
  rc=0; TJ_LIST_JSON="$shape" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
    "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
  if [ "$rc" -eq 5 ] && grep -q '^error=cli_list_failed store=test.myshopify.com token_source=env ' "$E" \
     && ! grep -q '^jq' "$E" && [ ! -s "$O" ]; then ok
  else bad "T51g-cli-list-bad-shape $shape" "rc=$rc out=$(head -c 120 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
done
# T51h: an empty wrapped listing is no themes (exit 0, no output), as an empty array is
rc=0; TJ_LIST_JSON='{"themes":[]}' SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$O" ]; then ok; else bad T51h-cli-list-wrapped-empty "rc=$rc out=$(head -c 120 "$O") err=$(head -c 200 "$E")"; fi

# --- themecli failure diagnostics: every cli_*_failed line names the store and the credential's
# origin; an auth rejection (the CLI's box-drawing "401 undefined") also names the per-store
# mismatch, since a Theme Access token is minted PER STORE.
# T53: the toml-token variant — the error line carries both facts and the hint names the mismatch
rc=0; TOML_PATH="$TT/single.toml" TJ_LIST_FAIL=401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T53-list-401-error-line 5 "$rc" "$E" "error=cli_list_failed store=acme-dev.myshopify.com token_source=toml"
if grep -q '^hint=.*PER STORE' "$E" && grep -q "$TT/single.toml" "$E" \
   && grep -q 'acme-dev.myshopify.com' "$E" && grep -q '401 undefined' "$E"; then ok
else bad T53b-list-401-hint "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi
# T53d: store and token both out of the toml — the remedy is that toml's password=, not TOML_PATH
if grep -qF "password= in $TT/single.toml [environments.development] is not acme-dev.myshopify.com" "$E" && ! grep -q 'TOML_PATH' "$E"; then ok
else bad T53d-list-401-toml-remedy "err=$(grep '^hint=' "$E" | head -c 400)"; fi
# T53c: verdict → fix → the CLI's own words; the raw tail is noise until the first two have run
if [ "$(grep -n 'error=cli_list_failed' "$E" | head -1 | cut -d: -f1)" -lt "$(grep -n '^hint=' "$E" | head -1 | cut -d: -f1)" ] \
   && [ "$(grep -n '^hint=' "$E" | head -1 | cut -d: -f1)" -lt "$(grep -n '401 undefined' "$E" | head -1 | cut -d: -f1)" ]; then ok
else bad T53c-list-401-order "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi

# T54: any other failure keeps the shape but must NOT claim an auth mismatch — a hint that names
# the wrong cause is worse than none
rc=0; TOML_PATH="$TT/single.toml" TJ_LIST_FAIL=other PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T54-list-other-error-line 5 "$rc" "$E" "error=cli_list_failed store=acme-dev.myshopify.com token_source=toml"
if ! grep -q '^hint=' "$E" && grep -q 'ENOTFOUND' "$E"; then ok
else bad T54b-list-other-no-hint "err=$(tr '\n' ';' < "$E" | head -c 300)"; fi

# T54c: `401` inside a request id is not a status code — the same silence as any other failure
rc=0; TOML_PATH="$TT/single.toml" TJ_LIST_FAIL=reqid PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T54c-list-reqid-error-line 5 "$rc" "$E" "error=cli_list_failed store=acme-dev.myshopify.com token_source=toml"
if ! grep -q '^hint=' "$E" && grep -q '7d401ef2' "$E"; then ok
else bad T54d-list-reqid-no-hint "err=$(tr '\n' ';' < "$E" | head -c 300)"; fi

# T54e: a timestamp `.401 ` or a dashed id `-401-` is not a status code either
rc=0; TOML_PATH="$TT/single.toml" TJ_LIST_FAIL=ts PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T54e-list-ts-error-line 5 "$rc" "$E" "error=cli_list_failed store=acme-dev.myshopify.com token_source=toml"
if ! grep -q '^hint=' "$E" && grep -q 'ab-401-cd' "$E"; then ok
else bad T54f-list-ts-no-hint "err=$(tr '\n' ';' < "$E" | head -c 300)"; fi

# T55: the env-token variant — the hint has to send the reader to the variable, not to a toml
rc=0; SHOPIFY_CLI_THEME_TOKEN=fake TJ_LIST_FAIL=401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
assert T55-list-401-env-token 5 "$rc" "$E" "error=cli_list_failed store=test.myshopify.com token_source=env"
if grep -qF 'came from $SHOPIFY_CLI_THEME_TOKEN' "$E" && ! grep -q 'came from .*\.toml' "$E"; then ok
else bad T55b-list-401-env-hint "err=$(tr '\n' ';' < "$E" | head -c 300)"; fi
# T55c: with --store overriding the toml the remedy is a token for THAT store, TOML_PATH included
if grep -q 'TOML_PATH pointing at a toml whose store= is test.myshopify.com' "$E"; then ok
else bad T55c-list-401-override-remedy "err=$(grep '^hint=' "$E" | head -c 400)"; fi

# T56: CLI 4.x under --json reports the rejection on STDOUT and leaves stderr empty — the hint and
# the tail must still see it, or the failure line stands alone with a blank tail
rc=0; TOML_PATH="$TT/single.toml" TJ_LIST_FAIL=json401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T56-list-json401-error-line 5 "$rc" "$E" "error=cli_list_failed store=acme-dev.myshopify.com token_source=toml"
if grep -q '^hint=.*PER STORE' "$E" && grep -q '^Error connecting to your store .*401 undefined' "$E" \
   && grep -qF "came from $TT/single.toml [environments.development] and the request went to acme-dev.myshopify.com" "$E" \
   && [ "$(grep -n '^hint=' "$E" | head -1 | cut -d: -f1)" -lt "$(grep -n '^Error connecting' "$E" | head -1 | cut -d: -f1)" ]; then ok
else bad T56b-list-json401-hint-and-tail "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi
# T56c: the same envelope through set's push
rc=0; TOML_PATH="$TT/single.toml" TJ_PUSH_FAIL=json401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
assert T56c-push-json401-error-line 5 "$rc" "$E" "error=cli_push_failed theme=2 store=acme-dev.myshopify.com token_source=toml"
if grep -q '^hint=.*PER STORE' "$E" && grep -q 'Invalid API key or access token' "$E"; then ok
else bad T56d-push-json401-hint "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi
# T56e: an error envelope is never a listing, whatever the exit code says
rc=0; TOML_PATH="$TT/single.toml" TJ_LIST_FAIL=json0 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
assert T56e-list-json-envelope-rc0 5 "$rc" "$E" "error=cli_list_failed"
if [ ! -s "$O" ] && grep -q 'something odd' "$E" && ! grep -q '^hint=' "$E"; then ok
else bad T56f-list-json-envelope-no-themes "out=$(head -c 160 "$O") err=$(tr '\n' ';' < "$E" | head -c 300)"; fi

# T57: a --store the toml block does not name never gets that block's token (minted for the
# block's store, it can only 401) — with no env token the CLI's own login authenticates instead
rc=0; L="$TMP/tjl57"; : > "$L"
TOML_PATH="$TT/single.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store acme-uk >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"name":"Dev"' "$O" && grep -q 'argv=theme list --store acme-uk\.myshopify\.com ' "$L" \
   && grep -qx 'token=' "$L" && ! grep -q 'shptka_fixture1234' "$L" \
   && grep -q '^auth=cli-session store=acme-uk.myshopify.com toml_store=acme-dev ' "$E"; then ok
else bad T57-foreign-store-session "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T57b: the same store spelled as a domain is NOT foreign — the toml token still goes
rc=0; L="$TMP/tjl57b"; : > "$L"
TOML_PATH="$TT/single.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store acme-dev.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^token=shptka_fixture1234$' "$L" && ! grep -q 'auth=cli-session' "$E"; then ok
else bad T57b-same-store-keeps-toml-token "rc=$rc err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T57c: on the auto engine the probe answers yes for the session, so a missing admin credential
# still falls back — and the note names the session, not a Theme Access token
rc=0; L="$TMP/tjl57c"; : > "$L"
TOML_PATH="$TT/single.toml" FAKE_RUNNER_MODE=nocreds TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --store acme-uk >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'using the theme-CLI engine (Shopify CLI session)' "$E" && grep -qx 'token=' "$L"; then ok
else bad T57c-auto-foreign-store-session "rc=$rc err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T57d: a session that cannot reach the store says so — token_source=session, the login remedy and
# whose token the toml holds; never the per-store Theme Access hint (no token was sent)
rc=0; TOML_PATH="$TT/single.toml" TJ_LIST_FAIL=session PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store acme-uk >"$O" 2>"$E" || rc=$?
assert T57d-session-fail-error-line 5 "$rc" "$E" "error=cli_list_failed store=acme-uk.myshopify.com token_source=session"
if grep -qF "hint=no Theme Access token for acme-uk.myshopify.com (the password= in $TT/single.toml [environments.development] is acme-dev's" "$E" \
   && grep -q 'shopify auth login' "$E" && ! grep -q 'PER STORE' "$E"; then ok
else bad T57e-session-fail-hint "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi

# T60: an expired CLI session makes `shopify theme …` run its device-code login — a browser, minutes
# of polling, then "Device authorization failed" with any exit status. It is error=auth_expired
# ahead of every other verdict (never cli_list_failed, never ok=), with the login hint and without
# the one-time link; stdin is closed, so the CLI never reads the caller's input.
tj_set_session() { # tj_set_session — themecli `set` on the CLI session (a --store the toml does not name)
  TOML_PATH="$TT/single.toml" PATH="$TJSHIM:$PATH" \
    "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --store acme-uk \
    --theme 2 --file templates/product.json --from "$TV/new.json"
}
for d in device0 device1; do
  rc=0; L="$TMP/tjl60$d"; : > "$L"; SL="$TMP/tjs60$d"
  printf 'y\n' | TJ_LIST_FAIL=$d TJ_CLI_LOG="$L" TJ_STDIN_LOG="$SL" tj_set_session >"$O" 2>"$E" || rc=$?
  assert "T60-$d-auth-expired" 5 "$rc" "$E" "^error=auth_expired store=acme-uk.myshopify.com token_source=session$"
  if grep -q '^hint=.*shopify auth login' "$E" && grep -q 'Device authorization failed' "$E" \
     && ! grep -q 'activate-with-code\|cli_list_failed\|theme_not_found' "$E" && ! grep -q '"ok"' "$O" \
     && ! grep -q 'argv=theme push' "$L" && [ ! -s "$SL" ]; then ok
  else bad "T60b-$d-classified-first" "out=$(head -c 120 "$O") err=$(tr '\n' ';' < "$E" | head -c 400) stdin=$(head -c 20 "$SL")"; fi
done
# T60c: the push itself running into the login (exit 0, an empty envelope) is no write: no read-back, no ok=
rc=0; C60="$TMP/tj60-pulls"; : > "$C60"
TJ_PUSH_FAIL=device0 TJ_PULL_COUNT="$C60" TJ_PULL_BODY="$TV/new.json" tj_set_session >"$O" 2>"$E" || rc=$?
assert T60c-push-device-exit0 5 "$rc" "$E" "^error=auth_expired store=acme-uk.myshopify.com token_source=session$"
if [ ! -s "$C60" ] && ! grep -q '"ok"' "$O" && ! grep -q 'upload_rejected\|cli_push_failed' "$E"; then ok
else bad T60d-push-device-no-readback "pulls=$(cat "$C60") out=$(head -c 120 "$O") err=$(tr '\n' ';' < "$E" | head -c 300)"; fi
# T60e: a login that blocks is stopped as soon as its link shows, not after the wait
rc=0; t0=$(date +%s)
FE_THEME_JSON_CLI_WAIT=30 TJ_LIST_FAIL=devicehang tj_set_session >"$O" 2>"$E" || rc=$?
t=$(( $(date +%s) - t0 ))
assert T60e-device-hang-auth-expired 5 "$rc" "$E" "^error=auth_expired "
if [ "$t" -lt 10 ]; then ok; else bad T60f-device-hang-stopped-on-sight "took ${t}s"; fi
# T60g: a CLI that hangs silently is stopped after FE_THEME_JSON_CLI_WAIT seconds
rc=0; t0=$(date +%s)
FE_THEME_JSON_CLI_WAIT=1 TJ_LIST_FAIL=hang tj_set_session >"$O" 2>"$E" || rc=$?
t=$(( $(date +%s) - t0 ))
assert T60g-hang-timeout 5 "$rc" "$E" "^error=cli_timeout store=acme-uk.myshopify.com token_source=session seconds=1 "
if [ "$t" -lt 10 ] && grep -q '^hint=.*FE_THEME_JSON_CLI_WAIT' "$E" && ! grep -q '"ok"' "$O"; then ok
else bad T60h-hang-bounded "took ${t}s err=$(tr '\n' ';' < "$E" | head -c 300)"; fi
# T60i: every call runs with SHOPIFY_FLAG_NO_INPUT=1, and the CLI's no-prompt refusal on an expired
# session is auth_expired with the login hint, not cli_list_failed
rc=0; L="$TMP/tjl60i"; : > "$L"
TJ_LIST_FAIL=noinput TJ_CLI_LOG="$L" tj_set_session >"$O" 2>"$E" || rc=$?
assert T60i-noinput-auth-expired 5 "$rc" "$E" "^error=auth_expired store=acme-uk.myshopify.com token_source=session$"
if grep -qx 'no_input=1' "$L" && ! grep -q 'no_input=$' "$L" && grep -q '^hint=.*shopify auth login' "$E" \
   && ! grep -q 'cli_list_failed' "$E" && ! grep -q '"ok"' "$O"; then ok
else bad T60j-noinput-flag-and-hint "log=$(grep -v token "$L" | tr '\n' ';') err=$(tr '\n' ';' < "$E" | head -c 300)"; fi
# T61: "invalid response from authentication service (HTTP 504)" is retried once. A 504 then a good
# listing succeeds; two 504s are auth_service_unavailable (transient, never auth_expired or
# cli_list_failed); a 504 then an expired session is auth_expired with the 504 note ahead of it.
tj_themes_session() { TOML_PATH="$TT/single.toml" PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store acme-uk; }
rc=0; L="$TMP/tjl61a"; : > "$L"; C61="$TMP/tj61a-lists"; : > "$C61"
TJ_LIST_FAIL=auth504thenok TJ_LIST_COUNT="$C61" TJ_CLI_LOG="$L" tj_themes_session >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"name":"Dev"' "$O" && [ "$(grep -c 'argv=theme list' "$L")" = 2 ] \
   && grep -q '^note=auth_service_504 store=acme-uk.myshopify.com token_source=session ' "$E" && ! grep -q '^error=' "$E"; then ok
else bad T61a-auth-504-retried "rc=$rc lists=$(grep -c 'argv=theme list' "$L") out=$(head -c 120 "$O") err=$(tr '\n' ';' < "$E" | head -c 300)"; fi
rc=0; L="$TMP/tjl61b"; : > "$L"
TJ_LIST_FAIL=auth504 TJ_CLI_LOG="$L" tj_themes_session >"$O" 2>"$E" || rc=$?
assert T61b-auth-504-twice 5 "$rc" "$E" "^error=auth_service_unavailable store=acme-uk.myshopify.com token_source=session "
if [ "$(grep -c 'argv=theme list' "$L")" = 2 ] && grep -q '^hint=a transient outage' "$E" \
   && ! grep -q '^error=auth_expired\|cli_list_failed' "$E" && [ ! -s "$O" ]; then ok
else bad T61c-auth-504-twice-classified "lists=$(grep -c 'argv=theme list' "$L") err=$(tr '\n' ';' < "$E" | head -c 400)"; fi
rc=0; C61d="$TMP/tj61d-lists"; : > "$C61d"
TJ_LIST_FAIL=auth504thennoinput TJ_LIST_COUNT="$C61d" tj_themes_session >"$O" 2>"$E" || rc=$?
assert T61d-auth-504-then-expired 5 "$rc" "$E" "^error=auth_expired store=acme-uk.myshopify.com token_source=session$"
if grep -q '^note=auth_service_504 ' "$E" && ! grep -q 'auth_service_unavailable\|cli_list_failed' "$E"; then ok
else bad T61e-auth-504-note-before-expired "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi
# T60k: a read-back that hangs after a push that went through is no CLI failure (exit 5) but the
# unconfirmed-state verdict: note=cli_timeout per attempt, every retry run, error=verify_read_failed, exit 6
rc=0; C60k="$TMP/tj60k-pulls"; : > "$C60k"; t0=$(date +%s)
FE_THEME_JSON_CLI_WAIT=1 TJ_PULL_FAIL=hang TJ_PULL_COUNT="$C60k" tj_set_session >"$O" 2>"$E" || rc=$?
t=$(( $(date +%s) - t0 ))
if [ "$rc" -eq 6 ] && grep -q '^error=verify_read_failed engine=themecli theme=2 ' "$O" \
   && [ "$(grep -c '^note=cli_timeout store=acme-uk.myshopify.com ' "$E")" -eq 3 ] \
   && ! grep -q '^error=cli_timeout' "$E" && [ "$t" -lt 15 ]; then ok
else bad T60k-readback-hang-exit6 "rc=$rc took ${t}s out=$(head -c 160 "$O") err=$(tr '\n' ';' < "$E" | head -c 400)"; fi

# T58e (bug): a resolved block naming ANOTHER store is not the end of the search — a sibling block
# naming the --store holds that store's own token, and the default `dev` block existing must not
# decide whether it is used (without `dev` the ambiguous-file pick already reached it)
printf '[environments.dev]\nstore = "acme-dev"\npassword = "shptka_devAAA"\n\n[environments.uat]\nstore = "acme-uat"\npassword = "shptka_uatBBB"\n' > "$TT/multi.toml"
rc=0; L="$TMP/tjl58e"; : > "$L"
TOML_PATH="$TT/multi.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store acme-uat >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=theme list --store acme-uat\.myshopify\.com ' "$L" \
   && grep -q '^token=shptka_uatBBB$' "$L" && ! grep -q 'shptka_devAAA' "$L" && ! grep -q 'auth=cli-session' "$E"; then ok
else bad T58e-sibling-block-token "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T58f: a --store no block names still falls to the session, and the auth line names the block
# whose token was held back (the resolution put back after the failed search, not the last one tried)
rc=0; L="$TMP/tjl58f"; : > "$L"
TOML_PATH="$TT/multi.toml" TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store acme-uk >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'token=' "$L" \
   && grep -q '^auth=cli-session store=acme-uk.myshopify.com toml_store=acme-dev toml_env=dev ' "$E"; then ok
else bad T58f-no-sibling-session "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T58g: that sibling token rejected — the hint names the store and the block the token came from,
# and the remedy is that block's password=, not a different toml
rc=0; TOML_PATH="$TT/multi.toml" TJ_LIST_FAIL=json401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli --store acme-uat >"$O" 2>"$E" || rc=$?
assert T58g-sibling-401-error-line 5 "$rc" "$E" "error=cli_list_failed store=acme-uat.myshopify.com token_source=toml"
if grep -qF "came from $TT/multi.toml [environments.uat] and the request went to acme-uat.myshopify.com" "$E" \
   && grep -qF "the password= in $TT/multi.toml [environments.uat] is not acme-uat.myshopify.com's" "$E"; then ok
else bad T58h-sibling-401-hint-names-block "err=$(grep '^hint=' "$E" | head -c 400)"; fi
# T58i: SHOPIFY_FLAG_ENVIRONMENT picking the block — the hint names THAT block, not just the path
rc=0; TOML_PATH="$TT/multi.toml" SHOPIFY_FLAG_ENVIRONMENT=uat TJ_LIST_FAIL=json401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --engine themecli >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -qF "came from $TT/multi.toml [environments.uat] and the request went to acme-uat.myshopify.com" "$E"; then ok
else bad T58i-flag-env-401-hint-names-block "rc=$rc err=$(grep '^hint=' "$E" | head -c 400)"; fi

# T59: the same rejection through get's pull and set's push carries the same two facts and the
# same hint, in the same order, and still exits 5 — the hint helper must never eat the exit
rc=0; TOML_PATH="$TT/single.toml" TJ_PULL_FAIL=401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" get --engine themecli --theme 2 --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T59-pull-401-error-line 5 "$rc" "$E" "error=cli_pull_failed theme=2 store=acme-dev.myshopify.com token_source=toml"
if grep -q '^hint=.*PER STORE' "$E" \
   && [ "$(grep -n '^hint=' "$E" | head -1 | cut -d: -f1)" -lt "$(grep -n '401 undefined' "$E" | head -1 | cut -d: -f1)" ]; then ok
else bad T59b-pull-401-hint "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi
rc=0; TOML_PATH="$TT/single.toml" TJ_PUSH_FAIL=401 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" set --engine themecli --theme 2 --file templates/product.json \
  --from "$TMP/snap.json" >"$O" 2>"$E" || rc=$?
assert T59c-push-401-error-line 5 "$rc" "$E" "error=cli_push_failed theme=2 store=acme-dev.myshopify.com token_source=toml"
if grep -q '^hint=.*PER STORE' "$E" && grep -q '401 undefined' "$E"; then ok
else bad T59d-push-401-hint "err=$(tr '\n' ';' < "$E" | head -c 400)"; fi
# T59e: a pull that fails for any other reason names the facts and stays silent on auth
rc=0; TOML_PATH="$TT/single.toml" TJ_PULL_FAIL=1 PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" get --engine themecli --theme 2 --file templates/product.json >"$O" 2>"$E" || rc=$?
assert T59e-pull-503-error-line 5 "$rc" "$E" "error=cli_pull_failed theme=2 store=acme-dev.myshopify.com token_source=toml"
if ! grep -q '^hint=' "$E"; then ok; else bad T59f-pull-503-no-hint "err=$(tr '\n' ';' < "$E" | head -c 300)"; fi

# T62 (bug): `get --store <other store>` with NO toml reachable (a cwd outside the checkout, or a
# worktree's shared .claude/tasks) printed only gql's no_admin_token hints: the theme-CLI probe
# needed a toml token, though a fixed store runs on the CLI's logged-in session without one
TN="$TMP/tj62-none/shopify.theme.toml"
rc=0; L="$TMP/tjl62"; : > "$L"
TOML_PATH="$TN" FAKE_RUNNER_MODE=nocreds TJ_CLI_LOG="$L" TJ_PULL_BODY="$TV/new.json" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" get --store acme-uk.myshopify.com --theme 2 --file templates/product.json \
  --out "$TMP/tj62.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && cmp -s "$TMP/tj62.json" "$TV/new.json" \
   && grep -q 'argv=theme pull --store acme-uk\.myshopify\.com ' "$L" && grep -qx 'token=' "$L" \
   && grep -q '^auth=cli-session store=acme-uk.myshopify.com toml_store=- ' "$E" \
   && grep -q 'using the theme-CLI engine (Shopify CLI session)' "$E"; then ok
else bad T62-no-toml-get-session "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T62b: `themes` and `set` take the same decision from the same probe — no command falls back alone
rc=0; L="$TMP/tjl62b"; : > "$L"
TOML_PATH="$TN" FAKE_RUNNER_MODE=nocreds TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes --store acme-uk >"$O" 2>"$E" || rc=$?
rc2=0; TOML_PATH="$TN" FAKE_RUNNER_MODE=nocreds TJ_CLI_LOG="$L" TJ_PUSH_SAVE="$TMP/tj62b.json" TJ_PULL_BODY="$TMP/tj62b.json" \
  PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" set --store acme-uk --theme 2 \
  --file templates/product.json --from "$TV/new.json" >"$TMP/tj62b.out" 2>"$E" || rc2=$?
if [ "$rc" -eq 0 ] && grep -q '"name":"Dev"' "$O" && [ "$rc2" -eq 0 ] && grep -q '"engine":"themecli"' "$TMP/tj62b.out" \
   && grep -q 'argv=theme push --store acme-uk\.myshopify\.com ' "$L" && ! grep -q '^token=.' "$L"; then ok
else bad T62b-themes-set-same-fallback "rc=$rc rc2=$rc2 out=$(head -c 160 "$TMP/tj62b.out") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T62c: a toml naming the store with no password= is the same case — the session on the toml's store
printf '[environments.dev]\nstore = "acme-nopw"\n' > "$TT/nopw.toml"
rc=0; L="$TMP/tjl62c"; : > "$L"
TOML_PATH="$TT/nopw.toml" FAKE_RUNNER_MODE=nocreds TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" themes >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'argv=theme list --store acme-nopw\.myshopify\.com ' "$L" && grep -qx 'token=' "$L" \
   && grep -q '^auth=cli-session store=acme-nopw.myshopify.com toml_store=- toml_env=dev ' "$E"; then ok
else bad T62c-toml-without-password-session "rc=$rc log=$(grep -v token "$L" | tr '\n' ';') err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T62d: truly no engine — no store anywhere: gql's reason AND the theme-CLI's, nothing invoked
rc=0; L="$TMP/tjl62d"; : > "$L"
TOML_PATH="$TN" FAKE_RUNNER_MODE=nocreds TJ_CLI_LOG="$L" PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -q 'error=no_admin_token' "$E" && [ ! -s "$L" ] \
   && grep -qF "hint=themecli_unavailable (no store to run on: no --store/\$SHOPIFY_STORE and no store= in $TN)" "$E" \
   && ! grep -q 'error=shopify_cli_not_found' "$E"; then ok
else bad T62d-no-engine-names-both "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi
# T62e: …and with a store but no `shopify` CLI on PATH, that is the theme-CLI's reason
NOSHOP="$TMP/noshop-bin"
path_without "$NOSHOP" shopify \
  jq perl mktemp cmp cat sed tr wc grep awk dirname mkdir head tail cp sleep rm touch bash ls sort
rc=0; TOML_PATH="$TN" FAKE_RUNNER_MODE=nocreds PATH="$NOSHOP" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" get --store acme-uk --theme 2 --file templates/product.json >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -q 'error=no_admin_token' "$E" \
   && grep -qF 'hint=themecli_unavailable (no shopify CLI on PATH)' "$E" \
   && [ "$(grep -cx 'error=shopify_cli_not_found' "$E")" -eq 1 ]; then ok
else bad T62e-no-cli-names-both "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi

# T64: `locate <id>` — which store holds a theme: `themes` once per candidate store (base's QA
# registry beside fe, plus the toml's store), the first listing carrying the id wins
LOC="$TMP/tjloc"; mkdir -p "$LOC/repo/fe/scripts" "$LOC/repo/base/scripts" "$LOC/themes"
cp "$TJDIR/theme-json.sh" "$TJDIR/_shopify-common.sh" "$TJDIR/shopify-admin-gql.sh" "$LOC/repo/fe/scripts/"
cat > "$LOC/repo/base/scripts/qa-stores.cjs" <<'J'
// registry stub: `list --json` in base's qa-stores.cjs shape (password masked)
if (process.argv[2] === 'list' && process.argv[3] === '--json') {
  process.stdout.write(JSON.stringify([{ domain: 'store-a.myshopify.com', alias: 'A', password: '***' },
    { domain: 'store-b.myshopify.com', alias: 'B' }]) + '\n');
} else process.exit(2);
J
printf '{"data":{"themes":{"nodes":[{"id":"gid://shopify/OnlineStoreTheme/11","name":"A Live","role":"MAIN"}]}}}\n' > "$LOC/themes/store-a.myshopify.com"
printf '{"data":{"themes":{"nodes":[{"id":"gid://shopify/OnlineStoreTheme/22","name":"B Dev","role":"DEVELOPMENT"}]}}}\n' > "$LOC/themes/store-b.myshopify.com"
printf '{"data":{"themes":{"nodes":[{"id":"gid://shopify/OnlineStoreTheme/33","name":"C Preview","role":"UNPUBLISHED"}]}}}\n' > "$LOC/themes/store-c.myshopify.com"
# the not-found line's scope tail, per candidate source
LS_STORES=' (only the --stores list was searched — add the store to --stores)'
LS_STORE=' (only --store was searched — pass --stores <a,b,…> to search more stores)'
LS_DEFAULT=" (only stores in base's QA registry, \$SHOPIFY_STORE and the toml were searched — pass --stores <a,b,…> to name more, or register the store with base's qa-stores.cjs set <domain>)"
tj_locate() { # tj_locate <script> <args…> — the stub runner answers per --store from $LOC/themes
  local sc="$1"; shift
  FAKE_THEMES_DIR="$LOC/themes" TOML_PATH="${LOC_TOML:-$TN}" "$BASH_BIN" "$sc" locate "$@"
}
rc=0; tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 22 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = 'store=store-b.myshopify.com theme=22 name=B Dev role=DEVELOPMENT' ]; then ok
else bad T64-locate-registry-store "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T64b: a gid names the same theme
rc=0; tj_locate "$LOC/repo/fe/scripts/theme-json.sh" gid://shopify/OnlineStoreTheme/11 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = 'store=store-a.myshopify.com theme=11 name=A Live role=MAIN' ]; then ok
else bad T64b-locate-gid "rc=$rc out=$(head -c 200 "$O")"; fi
# T64c: --stores replaces the registry; a miss is one stdout line with the count, exit 5
rc=0; tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 22 --stores store-a,store-a.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && [ "$(cat "$O")" = "error=theme_not_found stores=1 searched=store-a$LS_STORES" ]; then ok
else bad T64c-locate-not-found "rc=$rc out=$(head -c 200 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# T64d: a store whose listing fails is skipped with a note (never the end of the search), and a
# URL / upper-case spelling reaches the same store
rc=0; tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 22 --stores 'store-x, https://STORE-B.myshopify.com/' >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = 'store=store-b.myshopify.com theme=22 name=B Dev role=DEVELOPMENT' ] \
   && grep -q '^note=locate_skipped store=store-x.myshopify.com rc=5 (.*stub_store_unreachable' "$E"; then ok
else bad T64d-locate-skips-unreachable "rc=$rc out=$(head -c 200 "$O") err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
rc=0; tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 99 --stores store-x,store-a >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && [ "$(cat "$O")" = "error=theme_not_found stores=2 searched=store-x,store-a unreachable=1$LS_STORES" ]; then ok
else bad T64e-locate-not-found-unreachable "rc=$rc out=$(head -c 200 "$O")"; fi
# T64f: the toml's store is a candidate too
LOC_TOML="$TT/nopw.toml"; printf '[environments.dev]\nstore = "store-c"\n' > "$LOC_TOML"
rc=0; tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 33 >"$O" 2>"$E" || rc=$?
unset LOC_TOML
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = 'store=store-c.myshopify.com theme=33 name=C Preview role=UNPUBLISHED' ]; then ok
else bad T64f-locate-toml-store "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T64g: the plugin-cache layout (<cache>/fe/<ver>, <cache>/base/<ver>) takes base's HIGHEST version,
# compared as numbers — 0.10.1 beats 0.9.0, whose registry knows only store-a
mkdir -p "$LOC/cache/fe/0.6.1/scripts" "$LOC/cache/base/0.9.0/scripts" "$LOC/cache/base/0.10.1/scripts"
cp "$LOC/repo/fe/scripts/"* "$LOC/cache/fe/0.6.1/scripts/"
cp "$LOC/repo/base/scripts/qa-stores.cjs" "$LOC/cache/base/0.10.1/scripts/"
printf "process.stdout.write(JSON.stringify([{ domain: 'store-a.myshopify.com' }]) + '\\\\n');\n" > "$LOC/cache/base/0.9.0/scripts/qa-stores.cjs"
rc=0; tj_locate "$LOC/cache/fe/0.6.1/scripts/theme-json.sh" 22 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-b.myshopify.com theme=22 ' "$O"; then ok
else bad T64g-locate-cache-layout "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T64h: no registry beside fe and no toml store — nothing to search, said on both channels
rc=0; tj_locate "$TJDIR/theme-json.sh" 22 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && [ "$(cat "$O")" = "error=theme_not_found stores=0 searched=-$LS_DEFAULT" ] \
   && grep -q '^note=locate_no_registry' "$E" && ! grep -q '^hint=' "$E"; then ok
else bad T64h-locate-no-candidates "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T64m: --store alone searches that one store — the registry (whose store-b holds 22) is not consulted
rc=0; tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 22 --store store-a >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && [ "$(cat "$O")" = "error=theme_not_found stores=1 searched=store-a$LS_STORE" ]; then ok
else bad T64m-locate-one-store "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T64n: no registry — every [environments.*] block's store is searched, even in a file whose blocks
# name different stores with none named dev (the resolver refuses to pick one; locate needs none)
LOC_TOML="$TT/multi-locate.toml"
printf '[environments.production]\nstore = "store-a"\n\n[environments.staging]\nstore = "store-b"\n' > "$LOC_TOML"
rc=0; tj_locate "$TJDIR/theme-json.sh" 22 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = 'store=store-b.myshopify.com theme=22 name=B Dev role=DEVELOPMENT' ] \
   && grep -q '^note=locate_no_registry' "$E"; then ok
else bad T64n-locate-toml-env-stores "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
rc=0; tj_locate "$TJDIR/theme-json.sh" 99 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && [ "$(cat "$O")" = "error=theme_not_found stores=2 searched=store-a,store-b$LS_DEFAULT" ]; then ok
else bad T64n2-locate-toml-env-searched "rc=$rc out=$(head -c 200 "$O")"; fi
unset LOC_TOML
# T64k: an Admin token another store rejects (401) re-runs that store once on the theme CLI
rc=0; L="$TMP/tjl64k"; : > "$L"
FAKE_RUNNER_MODE=http401 TJ_CLI_LOG="$L" TJ_LIST_JSON='[{"id":22,"name":"B Dev","role":"development"}]' PATH="$TJSHIM:$PATH" \
  tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 22 --stores store-b >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = 'store=store-b.myshopify.com theme=22 name=B Dev role=DEVELOPMENT' ] \
   && grep -q '^argv=theme list --store store-b\.myshopify\.com ' "$L"; then ok
else bad T64k-locate-401-falls-back-to-cli "rc=$rc out=$(head -c 200 "$O") err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# …and an explicit --engine token keeps the 401 as that store's failure
rc=0; FAKE_RUNNER_MODE=http401 PATH="$TJSHIM:$PATH" \
  tj_locate "$LOC/repo/fe/scripts/theme-json.sh" 22 --stores store-b --engine token >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q '^note=locate_skipped store=store-b.myshopify.com rc=5 (error=http_401' "$E"; then ok
else bad T64k2-locate-gql-401-skipped "rc=$rc out=$(head -c 200 "$O") err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T64l: the claude.ai-synced layout after a resync — fe~g2 beside base~g1 and base~g3: the highest wins
mkdir -p "$LOC/synced/fe~g2/scripts" "$LOC/synced/base~g1/scripts" "$LOC/synced/base~g3/scripts"
cp "$LOC/repo/fe/scripts/"* "$LOC/synced/fe~g2/scripts/"
cp "$LOC/repo/base/scripts/qa-stores.cjs" "$LOC/synced/base~g3/scripts/"
printf "process.stdout.write(JSON.stringify([{ domain: 'store-a.myshopify.com' }]) + '\\\\n');\n" > "$LOC/synced/base~g1/scripts/qa-stores.cjs"
rc=0; tj_locate "$LOC/synced/fe~g2/scripts/theme-json.sh" 22 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-b.myshopify.com theme=22 ' "$O"; then ok
else bad T64l-locate-synced-generation "rc=$rc out=$(head -c 200 "$O") err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
# T64i: the id is required, and validated
rc=0; tj_locate "$TJDIR/theme-json.sh" >"$O" 2>"$E" || rc=$?
assert T64i-locate-needs-id 2 "$rc" "$E" "error=usage (locate needs a theme id"
rc=0; tj_locate "$TJDIR/theme-json.sh" abc >"$O" 2>"$E" || rc=$?
assert T64j-locate-bad-id 2 "$rc" "$E" "error=bad_theme_id"

# T66: `where-used <section-type>` — which templates and section groups of a theme hold a section of
# that type, read from the store: one hit line per instance, then the count line
WU="$TMP/tjwu"; mkdir -p "$WU/tree/templates/customers" "$WU/tree/sections"
printf '/* banner */\n{"sections":{"main":{"type":"main-product"},"cmp":{"type":"comparison","settings":{"x":"/* not a comment */"}}},"order":["main","cmp"]}' > "$WU/tree/templates/product.json"
printf '{"sections":{"c1":{"type":"comparison"}},"order":["c1"]}' > "$WU/tree/templates/customers/account.json"
printf '{"type":"header","name":"Header","sections":{"h":{"type":"header"}},"order":["h"]}' > "$WU/tree/sections/header-group.json"
printf '{"sections":{"c9":{"type":"comparison"}},"order":["c9"]}' > "$WU/tree/templates/collection.json"
wu_page() { # wu_page <hasNext> <files…> → a FeWhereUsedFiles envelope over $WU/tree
  local nx="$1"; shift
  local f nodes="[]"
  for f in "$@"; do nodes="$(jq -c --arg f "$f" --rawfile b "$WU/tree/$f" '. + [{filename: $f, body: {content: $b}}]' <<< "$nodes")"; done
  jq -nc --argjson n "$nodes" --argjson nx "$nx" \
    '{data:{shop:{myshopifyDomain:"stub.myshopify.com"},theme:{id:"gid://shopify/OnlineStoreTheme/2",files:{nodes:$n,pageInfo:{hasNextPage:$nx,endCursor:(if $nx then "c1" else null end)},userErrors:[]}}}}'
}
wu_page true templates/product.json templates/customers/account.json sections/header-group.json > "$WU/p1.json"
wu_page false templates/collection.json > "$WU/p2.json"
rc=0; FAKE_WU_PAGE1="$WU/p1.json" FAKE_WU_PAGE2="$WU/p2.json" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --theme 2 >"$O" 2>"$E" || rc=$?
want='store=stub.myshopify.com theme=2 file=templates/collection.json section=c9
store=stub.myshopify.com theme=2 file=templates/customers/account.json section=c1
store=stub.myshopify.com theme=2 file=templates/product.json section=cmp
count=3 store=stub.myshopify.com theme=2 files=4 engine=gql'
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = "$want" ]; then ok
else bad T66-where-used-gql-paged "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# T66b: no --theme → the store's live theme (role MAIN; the stub lists Live = 1)
rc=0; FAKE_WU_PAGE1="$WU/p2.json" "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=stub.myshopify.com theme=1 file=templates/collection.json section=c9$' "$O" \
   && [ "$(tail -1 "$O")" = 'count=1 store=stub.myshopify.com theme=1 files=1 engine=gql' ]; then ok
else bad T66b-where-used-live-default "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# T66c: zero hits is an answer (exit 0, count=0); a file that does not parse is named on stderr
printf '{"sections": {' > "$WU/tree/templates/broken.json"
wu_page false templates/broken.json templates/collection.json > "$WU/p3.json"
rc=0; FAKE_WU_PAGE1="$WU/p3.json" "$BASH_BIN" "$TJDIR/theme-json.sh" where-used no-such-type --theme 2 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = 'count=0 store=stub.myshopify.com theme=2 files=2 engine=gql' ] \
   && grep -q '^note=where_used_unparsed file=templates/broken.json ' "$E"; then ok
else bad T66c-where-used-zero-and-unparsed "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
rm -f "$WU/tree/templates/broken.json"
# T66d: the section type is required
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" where-used --theme 2 >"$O" 2>"$E" || rc=$?
assert T66d-where-used-needs-type 2 "$rc" "$E" "error=usage (where-used needs a section type"
# T66e: themecli — one glob pull (templates/*.json, templates/**/*.json, sections/*.json) into a temp
# dir, the live theme taken from the CLI listing
L="$TMP/tj66e.log"; : > "$L"
rc=0; TJ_CLI_LOG="$L" TJ_PULL_TREE="$WU/tree" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  TJ_LIST_JSON='[{"id":7,"name":"Live","role":"live"},{"id":2,"name":"Dev","role":"development"}]' \
  "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c '^store=test.myshopify.com theme=7 file=templates/' "$O")" -eq 3 ] \
   && [ "$(tail -1 "$O")" = 'count=3 store=test.myshopify.com theme=7 files=4 engine=themecli' ] \
   && grep -q "argv=theme pull --store test.myshopify.com --theme 7 .*--only templates/\*.json --only templates/\*\*/\*.json --only sections/\*.json --nodelete" "$L"; then ok
else bad T66e-where-used-themecli "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep argv "$L" | tr '\n' ';') err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# T66f: auto with no Admin credentials says so on stderr and runs on the theme CLI
rc=0; FAKE_RUNNER_MODE=nocreds TJ_PULL_TREE="$WU/tree" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --theme 2 --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^note=gql engine unavailable (admin credentials not set up)' "$E" \
   && [ "$(tail -1 "$O")" = 'count=3 store=test.myshopify.com theme=2 files=4 engine=themecli' ]; then ok
else bad T66f-where-used-auto-fallback "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# T66g: --stores runs once per store, hit lines passed through, an unreachable store skipped and
# counted, one total line last
rc=0; FAKE_WU_PAGE1="$WU/p2.json" FAKE_WU_FAIL_STORE=store-x.myshopify.com \
  "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --theme 2 --stores store-a,store-x,store-a.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c '^store=.* file=templates/collection.json section=c9$' "$O")" -eq 1 ] \
   && ! grep -q '^count=1 store=' "$O" \
   && [ "$(tail -1 "$O")" = 'count=1 stores=2 searched=store-a,store-x unreachable=1' ] \
   && grep -q '^note=where_used_skipped store=store-x.myshopify.com rc=5 (.*stub_store_unreachable' "$E"; then ok
else bad T66g-where-used-stores "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T66h: --stores under auto — a store whose Admin API answers 401 is re-run once on the theme CLI and
# counts as searched, not unreachable
L="$TMP/tj66h.log"; : > "$L"
rc=0; FAKE_WU_PAGE1="$WU/p2.json" FAKE_WU_401_STORE=store-b.myshopify.com TJ_CLI_LOG="$L" TJ_PULL_TREE="$WU/tree" \
  SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --theme 2 --stores store-a,store-b >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c '^store=store-b.myshopify.com theme=2 file=templates/' "$O")" -eq 3 ] \
   && grep -q '^store=stub.myshopify.com theme=2 file=templates/collection.json section=c9$' "$O" \
   && [ "$(tail -1 "$O")" = 'count=4 stores=2 searched=store-a,store-b' ] \
   && grep -q '^argv=theme pull --store store-b\.myshopify\.com --theme 2 ' "$L" \
   && ! grep -q '^note=where_used_skipped' "$E"; then ok
else bad T66h-where-used-stores-401-falls-back-to-cli "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep argv "$L" | tr '\n' ';') err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T66i: a file whose body is a URL or Base64 (not text) is named on stderr and counted as unread on
# the count line — a count over the text files alone never reads as complete
jq -c '.data.theme.files.nodes += [{filename:"templates/page.big.json",body:{url:"https://cdn.example/x"}},
  {filename:"sections/footer-group.json",body:{contentBase64:"e30="}}]' "$WU/p2.json" > "$WU/p4.json"
rc=0; FAKE_WU_PAGE1="$WU/p4.json" "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --theme 2 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(tail -1 "$O")" = 'count=1 store=stub.myshopify.com theme=2 files=1 engine=gql unread=2' ] \
   && grep -q '^note=where_used_body_not_text file=templates/page.big.json ' "$E" \
   && grep -q '^note=where_used_body_not_text file=sections/footer-group.json ' "$E"; then ok
else bad T66i-where-used-body-not-text "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T66j: --stores — a store that does not hold --theme is its own reason and key (no_theme=), not
# unreachable; unread files of a searched store add up on the last line
rc=0; FAKE_WU_PAGE1="$WU/p4.json" FAKE_WU_NOTHEME_STORE=store-n.myshopify.com \
  "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --theme 2 --stores store-a,store-n >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(tail -1 "$O")" = 'count=1 stores=2 searched=store-a,store-n no_theme=1 unread=2' ] \
   && grep -q '^note=where_used_skipped store=store-n.myshopify.com reason=theme_not_found theme=2$' "$E" \
   && ! grep -q 'unreachable=' "$O"; then ok
else bad T66j-where-used-stores-no-theme "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
# T66k: themecli with a --theme the CLI listing does not carry is theme_not_found, as on gql
rc=0; TJ_PULL_TREE="$WU/tree" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
  "$BASH_BIN" "$TJDIR/theme-json.sh" where-used comparison --theme 99 --engine themecli --store test.myshopify.com >"$O" 2>"$E" || rc=$?
assert T66k-where-used-themecli-theme-not-found 5 "$rc" "$E" "error=theme_not_found theme=99 (engine=themecli)"

unset FE_THEME_JSON_VERIFY_WAIT

# T49: themecli `get` — a pull of exactly the named file into a private dir, whose body reaches
# stdout through the same emit_file the gql engine uses (every earlier `get` case ran the stub runner)
tj_get_cli() { # tj_get_cli <log> <args…> — themecli `get --theme 2 --file templates/product.json`
  local log="$1"; shift
  TJ_CLI_LOG="$log" SHOPIFY_CLI_THEME_TOKEN=fake PATH="$TJSHIM:$PATH" \
    "$BASH_BIN" "$TJDIR/theme-json.sh" get --engine themecli --store test.myshopify.com \
    --theme 2 --file templates/product.json "$@"
}
L="$TMP/tj49.log"; : > "$L"
rc=0; TJ_PULL_BODY="$TMP/snap.json" tj_get_cli "$L" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(head -1 "$O")" = '{"a":1}' ] \
   && grep -q 'argv=theme pull --store test.myshopify.com --theme 2 --path .* --only templates/product.json --nodelete' "$L" \
   && ! grep -q 'theme list' "$L"; then ok
else bad T49-cli-get-body "rc=$rc out=$(head -c 120 "$O") err=$(head -c 160 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# T49b: --out lands the exact bytes and reports on stderr, the snapshot contract `set` restores from
rc=0; TJ_PULL_BODY="$TMP/snap.json" tj_get_cli /dev/null --out "$TMP/snap-cli.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && cmp -s "$TMP/snap-cli.json" "$TMP/snap.json" && [ ! -s "$O" ] \
   && grep -q "^ok=saved file=templates/product.json out=$TMP/snap-cli.json bytes=" "$E"; then ok
else bad T49b-cli-get-out "rc=$rc out=$(head -c 120 "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# T49c: a pull that succeeds without producing the file is file_not_found on this engine (the CLI
# exits 0 for an --only pattern that matches nothing)
rc=0; tj_get_cli /dev/null >"$O" 2>"$E" || rc=$?
assert T49c-cli-get-missing 5 "$rc" "$E" "error=file_not_found file=templates/product.json theme=2 (engine=themecli)"
# T49d: a failed pull is cli_pull_failed with the CLI's stderr tail, never an empty body
rc=0; TJ_PULL_FAIL=1 tj_get_cli /dev/null >"$O" 2>"$E" || rc=$?
assert T49d-cli-get-pull-failed 5 "$rc" "$E" "error=cli_pull_failed theme=2"
if grep -q 'could not pull (503)' "$E" && [ ! -s "$O" ]; then ok
else bad T49d-cli-get-pull-failed-tail "err=$(head -c 160 "$E" | tr '\n' ' ') out=$(head -c 80 "$O")"; fi

# T48: --file vetting. `--file` names a path INSIDE the theme, but themecli materializes it under
# a mktemp dir (`cp "$FROM" "$tmp/$FILE"`), so a `../` used to escape onto the local filesystem —
# and on BOTH engines a `set --file assets/… --from ~/.ssh/id_rsa` published a local secret on the
# theme's public CDN. The gate runs at dispatch, before any engine, which is what the
# runner/CLI-untouched half of each case pins: a refusal that already spoke to the store is not a
# refusal — an empty TJ_GQL_LOG is that assertion.
TJV="$TMP/tjvet"; mkdir -p "$TJV"
tjv_run() { # <label> <want-rc> <stderr-key> — rest is the theme-json.sh argv
  local label="$1" want="$2" key="$3"; shift 3
  local g="$TJV/gql.log" m="$TJV/cli.marker" rc=0
  : > "$g"; rm -f "$m"
  TJ_GQL_LOG="$g" TJ_CLI_MARKER="$m" SHOPIFY_CLI_THEME_TOKEN=fake TJ_PULL_BODY="$TMP/snap.json" \
    PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" "$@" \
    --store test.myshopify.com >"$O" 2>"$E" || rc=$?
  if [ "$want" -eq 0 ]; then   # the accepted shapes print their verdict on stdout, not stderr
    if [ "$rc" -eq 0 ] && grep -q "$key" "$O"; then ok
    else bad "$label" "rc=$rc out=$(head -c 160 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
    return 0
  fi
  assert "$label" "$want" "$rc" "$E" "$key"
  if [ ! -s "$g" ] && [ ! -e "$m" ]; then ok
  else bad "$label-no-engine" "an engine ran before the refusal: gql=$(wc -l < "$g" | tr -d ' ') cli=$([ -e "$m" ] && echo yes || echo no)"; fi
}
tjv_run T48a-get-traversal      2 error=bad_file get --theme 2 --file ../../x.json
tjv_run T48b-get-inner-dotdot   2 error=bad_file get --theme 2 --file templates/../../x.json
tjv_run T48c-get-absolute       2 error=bad_file get --theme 2 --file /etc/passwd
tjv_run T48d-get-empty-segment  2 error=bad_file get --theme 2 --file templates//a.json
tjv_run T48e-get-foreign-dir    2 error=bad_file get --theme 2 --file .git/config
tjv_run T48f-set-traversal      2 error=bad_file set --theme 2 --file ../../x.json --from "$TMP/snap.json"
# `set` narrows further: an asset is served from the theme's PUBLIC CDN, so the JSON content layer
# is the whole writable set — and the refusal names the CLI to use instead.
tjv_run T48g-set-asset          2 error=file_not_writable set --theme 2 --file assets/leak.txt --from "$TMP/snap.json"
tjv_run T48h-set-liquid         2 error=file_not_writable set --theme 2 --file snippets/x.liquid --from "$TMP/snap.json"
tjv_run T48i-set-nested-config  2 error=file_not_writable set --theme 2 --file config/sub/settings_data.json --from "$TMP/snap.json"
# …while the shapes the script exists for still go through, at any depth under templates/
tjv_run T48j-set-nested-template 0 '"ok":"upserted"' set --theme 2 --file templates/customers/account.json --from "$TMP/snap.json"
tjv_run T48k-set-section-group   0 '"ok":"upserted"' set --theme 2 --file sections/header-group.json --from "$TMP/snap.json"
# `get` keeps the broader read set — the same top-level dirs, JSON or not (nothing leaves the store
# on a read, and inspecting a rendered asset is a legitimate use)
rc=0; TJ_GQL_LOG="$TJV/gql.log" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file assets/app.js \
  --store test.myshopify.com >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(head -1 "$O")" = '{"a":1}' ]; then ok
else bad T48l-get-asset-allowed "rc=$rc out=$(head -c 120 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# --from vetting: whatever it names is what gets published, so the credential files an agent might
# reach for by name are refused before the upload (a deny list, not a sandbox)
FAKEHOME="$TMP/tjvet-home"; mkdir -p "$FAKEHOME/.ssh"
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\n' > "$FAKEHOME/.ssh/id_rsa"
tjv_run T48m-from-ssh-key 2 error=from_file_refused \
  set --theme 2 --file templates/product.json --from "$FAKEHOME/.ssh/id_rsa"
printf '{"a":1}\n' > "$FAKEHOME/.env.local"
tjv_run T48n-from-dotenv 2 error=from_file_refused \
  set --theme 2 --file templates/product.json --from "$FAKEHOME/.env.local"
# …and the deny list matches a RESOLVED path, not the string the caller typed: an agent whose cwd
# is $HOME names `.aws/credentials` with no leading slash, and a symlink hides the name entirely.
tjv_from_at() { # <label> <want-rc> <stderr-key> <cwd> — rest is the theme-json.sh argv
  local label="$1" want="$2" key="$3" dir="$4"; shift 4
  local g="$TJV/gql.log" m="$TJV/cli.marker" rc=0
  : > "$g"; rm -f "$m"
  ( cd "$dir" && TJ_GQL_LOG="$g" TJ_CLI_MARKER="$m" SHOPIFY_CLI_THEME_TOKEN=fake \
      TJ_PULL_BODY="$TMP/snap.json" PATH="$TJSHIM:$PATH" \
      "$BASH_BIN" "$TJDIR/theme-json.sh" "$@" --store test.myshopify.com ) >"$O" 2>"$E" || rc=$?
  if [ "$want" -eq 0 ]; then
    if [ "$rc" -eq 0 ] && grep -q "$key" "$O"; then ok
    else bad "$label" "rc=$rc out=$(head -c 160 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
    return 0
  fi
  assert "$label" "$want" "$rc" "$E" "$key"
  if [ ! -s "$g" ] && [ ! -e "$m" ]; then ok
  else bad "$label-no-engine" "an engine ran before the refusal: gql=$(wc -l < "$g" | tr -d ' ') cli=$([ -e "$m" ] && echo yes || echo no)"; fi
}
mkdir -p "$FAKEHOME/.aws"
printf 'aws_secret_access_key = s3cret\n' > "$FAKEHOME/.aws/credentials"
tjv_from_at T48o-from-relative-creds 2 error=from_file_refused "$FAKEHOME" \
  set --theme 2 --file templates/product.json --from .aws/credentials
# the target is VALID JSON (an SSO token cache), so only the deny list can be what refuses it
mkdir -p "$FAKEHOME/.aws/sso"
printf '{"accessToken":"s3cret"}\n' > "$FAKEHOME/.aws/sso/cache.json"
ln -sf .aws/sso/cache.json "$FAKEHOME/ok.json"
tjv_from_at T48p-from-symlink 2 error=from_file_refused "$FAKEHOME" \
  set --theme 2 --file templates/product.json --from ok.json
# …and a chain of links reaches the same bytes through an innocent middle name
ln -sf ok.json "$FAKEHOME/mid.json"
ln -sf mid.json "$FAKEHOME/chain.json"
tjv_from_at T48p2-from-symlink-chain 2 error=from_file_refused "$FAKEHOME" \
  set --theme 2 --file templates/product.json --from chain.json
# a plain relative --from is still the ordinary case and goes through
cp "$TMP/snap.json" "$FAKEHOME/good.json"
tjv_from_at T48q-from-relative-ok 0 '"ok":"upserted"' "$FAKEHOME" \
  set --theme 2 --file templates/product.json --from good.json

# T52: --env and --api-version do nothing in this script beyond reaching the runner — arriving in
# any other spelling silently drops the caller's non-default env file or API version
TJA="$TMP/tj-argv"; : > "$TJA"
rc=0; TJ_GQL_LOG="$TJA" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 --file templates/product.json \
  --store test.myshopify.com --env alt.env --api-version 2099-01 >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q -- '--env alt.env' "$TJA" && grep -q -- '--api-version 2099-01' "$TJA"; then ok
else bad T52-runner-flags-forwarded "rc=$rc argv=$(tr '\n' ';' < "$TJA") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# T52b: and each takes a value, so as the last arg it hits need_val before the runner is reached
for tf in --env --api-version; do
  rc=0; : > "$TJA"; TJ_GQL_LOG="$TJA" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 "$tf" >"$O" 2>"$E" || rc=$?
  assert "T52b-need-val[$tf]" 2 "$rc" "$E" "error=missing_value flag=$tf"
  if [ ! -s "$TJA" ]; then ok; else bad "T52b-no-engine[$tf]" "the runner ran before the usage error"; fi
done

# --- --help: `--help` / `-h` answers the call shape without a store, a runner or a parse — bare,
# after a command, and among a command's args ---------------------------------------------------
for ha in --help -h; do
  rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" "$ha" >"$O" 2>"$E" || rc=$?
  if [ "$rc" -eq 0 ] && grep -q 'theme-json.sh get  --theme' "$O" && [ ! -s "$E" ]; then ok
  else bad "T56-help[$ha]" "rc=$rc out=$(head -c 120 "$O") err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
done
# T56b: …and after a command too, which is where a model reaches for it
for hc in "get --help" "set -h" "themes --help"; do
  rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" $hc >"$O" 2>"$E" || rc=$?
  if [ "$rc" -eq 0 ] && grep -q 'theme-json.sh get  --theme' "$O"; then ok
  else bad "T56b-help[$hc]" "rc=$rc out=$(head -c 120 "$O") err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
done
# T56c: --help among a command's other args is still a usage question — no store is ever touched
rc=0; : > "$TJA"; TJ_GQL_LOG="$TJA" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 \
  --file templates/product.json --help >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'theme-json.sh get  --theme' "$O" && [ ! -s "$TJA" ]; then ok
else bad T56c-help-mid-args "rc=$rc argv=$(tr '\n' ';' < "$TJA") out=$(head -c 120 "$O")"; fi

# T57 (drift guard): --help prints the header's own `# Usage:` block. Two hand-maintained copies
# of a call shape are two copies free to disagree, and the header is the one a reader lands on.
TJH="$TMP/tj-usage-header"
awk '/^# Usage:/ { f = 1 } f { if ($0 == "#" || $0 !~ /^#( |$)/) exit; sub(/^# ?/, ""); print }' \
  "$TJ" > "$TJH"
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" --help >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(wc -l < "$TJH" | tr -d ' ')" -eq 8 ] && sed '$d' "$O" | diff -q - "$TJH" >/dev/null; then ok
else bad T57-help-matches-header "rc=$rc diff=$(sed '$d' "$O" | diff - "$TJH" | head -c 300 | tr '\n' ';')"; fi
# T57b: the pointer line that follows it names where the full contract lives
if [ "$(tail -1 "$O")" = "Full contract: the header of $TJDIR/theme-json.sh" ]; then ok
else bad T57b-help-pointer "tail=$(tail -1 "$O")"; fi
# T57c: the reference's copy of the three command lines is the same text (the third copy)
TJR="$ROOT/plugins/fe/references/theme-customizer-state.md"
if [ "$(grep -c '^theme-json.sh \(themes\|get\|set\|locate\|where-used\) ' "$TJR")" -eq 5 ] \
   && grep '^theme-json.sh \(themes\|get\|set\|locate\|where-used\) ' "$TJR" | diff -q - <(grep '^  theme-json.sh ' "$TJH" | sed 's/^  //') >/dev/null; then ok
else bad T57c-reference-matches-usage "diff=$(grep '^theme-json.sh ' "$TJR" | diff - <(sed 's/^  //' "$TJH" | grep '^theme-json.sh ') | head -c 300 | tr '\n' ';')"; fi
# T57d: the unknown_arg trailer lists every flag the parser accepts — a `--foo)` arm added above
# without a trailer update would leave the refusal lying about the accepted set
TJF="$(awk '/^while \[ \$# -gt 0 \]; do/ { f = 1 } f && /^done/ { exit } f && match($0, /^ *--[a-z-]+\)/) { s = substr($0, RSTART, RLENGTH); sub(/^ */, "", s); sub(/\)$/, "", s); print s }' "$TJ")"
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" get --bogus >"$O" 2>"$E" || rc=$?
missing=""; n=0
for fl in $TJF; do n=$((n + 1)); grep -q -- "flags:.* $fl\( \|;\)" "$E" || missing="$missing $fl"; done
if [ "$n" -ge 10 ] && [ -z "$missing" ]; then ok; else bad T57d-trailer-lists-flags "n=$n missing=[$missing] err=$(head -c 200 "$E")"; fi

# T58: the refusals name the way out — a guessed flag has to self-correct in one step
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" bogus >"$O" 2>"$E" || rc=$?
assert T58-unknown-command-trailer 2 "$rc" "$E" "error=unknown_command cmd='bogus' (use themes|get|set|locate|where-used; --help prints usage)"
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" get --key sections >"$O" 2>"$E" || rc=$?
assert T58b-unknown-arg-trailer 2 "$rc" "$E" "error=unknown_arg arg=--key (flags: --theme --file"
if grep -q -- '--file' "$E" && grep -q -- '--help prints usage' "$E"; then ok
else bad T58c-unknown-arg-names-flags "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# T58d: a positional path takes the same one-line correction
rc=0; "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme 2 templates/product.json >"$O" 2>"$E" || rc=$?
assert T58d-positional-refused 2 "$rc" "$E" "error=unknown_arg arg=templates/product.json (flags: --theme --file"

# ------------------------------------- shopify-admin-gql.sh against PATH shims --
SHIM="$TMP/shim"; mkdir -p "$SHIM"
GQLDIR="$TMP/gqlwork"; mkdir -p "$GQLDIR"
printf 'mutation FeX { thingCreate { id } }\n' > "$GQLDIR/mutation.graphql"
printf 'query FeY { shop { name } }\n' > "$GQLDIR/query.graphql"
printf '{"k":"v"}\n' > "$GQLDIR/vars.json"
# a multi-operation document: --operation must carve out ONE named block plus every fragment
printf 'query FeA {\n  shop { ...F }\n}\n\nmutation FeB {\n  thingCreate { id }\n}\n\nfragment F on Shop {\n  name\n}\n' > "$GQLDIR/multi.graphql"
# two operations on ONE line — a declaration reader anchored to the start of a line sees neither
printf 'query FeOne { shop { name } } query FeTwo { shop { id } }\n' > "$GQLDIR/oneline.graphql"
# a signature split across lines, and braces hiding inside a "string" and a # comment
printf 'query\n  FeSig($id: ID!) {\n  node(id: $id) { id }\n}\n' > "$GQLDIR/sig.graphql"
printf 'query FeNoisy {\n  shop(k: "a } b") { name }\n  # a } in a comment\n  localization { country { isoCode } }\n  ...FeG\n}\n\nfragment FeG on Shop {\n  name\n}\n' > "$GQLDIR/noisy.graphql"
# a """ block string is outside what the reader blanks out — the document is refused, not guessed at
printf 'query FeBlock($d: String = """x""") {\n  shop { name }\n}\n' > "$GQLDIR/block.graphql"
# a directive between the operation name and its selection set
printf 'query FeDir @someDirective {\n  shop { name }\n}\n\nquery FePlain {\n  shop { id }\n}\n' > "$GQLDIR/directive.graphql"
# a """ written inside a # comment is text — blanking comments is what the sanitizer is for
printf 'query FeHash {\n  # a """ here is prose, not a block string\n  shop { name }\n}\n\nquery FeOther {\n  shop { id }\n}\n' > "$GQLDIR/hashquotes.graphql"
# ONE operation carrying a real block string: nothing to narrow, so nothing to refuse
printf 'mutation FeSeed($x: String = """seed""") {\n  thingCreate { id }\n}\n' > "$GQLDIR/blockmut.graphql"
# a top-level token the reader does not know (schema SDL in a document meant to be executed)
printf 'type FeThing {\n  a: Int\n}\n\nquery FeSchema {\n  shop { name }\n}\n' > "$GQLDIR/schema.graphql"
# a UTF-8 BOM ahead of the first keyword — a multibyte-locale awk aborts on it mid-parse
printf '\357\273\277query FeBom {\n  shop { name }\n}\n' > "$GQLDIR/bom.graphql"
# a query and a mutation on ONE line — the hazard read is line-anchored no more
printf 'query FeML { shop { name } } mutation FeMM { thingCreate { id } }\n' > "$GQLDIR/onelinemix.graphql"

cat > "$SHIM/shopify" <<'FAKE'
#!/usr/bin/env bash
# $SHOPIFY_LOG counts invocations (one argv line each) — the only way to assert that the
# version probe and the doomed `store execute` were NOT paid a second time.
[ -n "${SHOPIFY_LOG:-}" ] && printf '%s\n' "$*" >> "$SHOPIFY_LOG"
# FAKE_VERSION set-but-EMPTY is its own fixture (a CLI that prints nothing), so the default only
# applies when the variable is unset
if [ "${1:-}" = "version" ]; then echo "${FAKE_VERSION-4.5.2}"; exit 0; fi
# SHOPIFY_QF_SAVE captures the --query-file the runner hands over — an extracted operation lives
# in a temp file the runner deletes right after the call
prev=""; for a in "$@"; do
  [ "$prev" = "--query-file" ] && [ -n "${SHOPIFY_QF_SAVE:-}" ] && cp "$a" "$SHOPIFY_QF_SAVE"
  prev="$a"
done
case "${FAKE_EXEC_MODE:-garbage}" in
  garbage) echo "unexpected CLI crash output" >&2; exit 1 ;;
  noauth)  echo "No stored app authentication found" >&2; exit 1 ;;
  # a CLI run under Claude Code: a host hint tag and NDJSON progress events around the real reason
  hintnoise) printf '%s\n' '<claude-code-hint kind="auth" text="run shopify store auth" />' \
               '{"type":"progress","step":"connecting"}' \
               '{"type":"error","message":"Unauthorized: the stored session expired for test-store.myshopify.com"}' >&2; exit 1 ;;
  denied)  printf '%s\n' '{"type":"progress","step":"execute"}' 'Access denied for products field. Required access: read_products' >&2; exit 1 ;;
  nostore) echo "Couldn't find store nope.myshopify.com" >&2; exit 1 ;;
  ok)      echo '{"ok":true}'; exit 0 ;;
  # the CLI's shape for a server-side GraphQL error: a phrase, then the {"errors":…} JSON boxed in
  # box-drawing bars; `gqlfail-noisy` is the phrase with nothing parseable behind it
  gqlfail) printf 'GraphQL operation failed\n│ {"errors":[{"message":"Field x does not exist"}]} │\n' >&2; exit 1 ;;
  gqlfail-noisy) printf 'GraphQL operation failed\n│ see the logs │\n' >&2; exit 1 ;;
  # a CLI that prints the FULL envelope instead of today's bare data — the runner's wrap must
  # recognize it rather than nest it one level deeper
  ok-envelope) echo '{"data":{"ok":true}}'; exit 0 ;;
  ok-errors)   echo '{"errors":[{"message":"Field x does not exist"}]}'; exit 0 ;;
esac
FAKE
cat > "$SHIM/curl" <<'FAKE'
#!/usr/bin/env bash
# emulates the exact flags the runner uses: -o <file>, -w '%{http_code}', --data @file, -K <cfg>
touch "${CURL_MARKER:-/dev/null}"
# CURL_ARGV records the argv as handed over — the transport timeouts live nowhere else.
# FAKE_CURL_RC is a transport failure (28 = --max-time expired), which produces no response file.
[ -n "${CURL_ARGV:-}" ] && printf '%s\n' "$*" >> "$CURL_ARGV"
[ -n "${FAKE_CURL_RC:-}" ] && exit "$FAKE_CURL_RC"
out=""; data=""; cfg=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) shift 2 ;;
    --data) data="$2"; shift 2 ;;
    -K) cfg="$2"; shift 2 ;;
    -H|-X) shift 2 ;;
    *) shift ;;
  esac
done
case "$data" in @*) cp "${data#@}" "${CURL_MARKER:-/dev/null}.body" 2>/dev/null || true ;; esac
# the token rides a private config file, never the argv — copy it out so a case can assert the
# header line is exactly the token (a stray comment/CR/quote there is the opaque-401 bug)
[ -n "$cfg" ] && cp "$cfg" "${CURL_MARKER:-/dev/null}.hdr" 2>/dev/null || true
body="${FAKE_HTTP_BODY:-}"; [ -n "$body" ] || body='{"data":{"ok":true}}'
printf '%s' "$body" > "${out:-/dev/null}"
printf '%s' "${FAKE_HTTP:-200}"
FAKE
chmod +x "$SHIM/shopify" "$SHIM/curl"

GQL_RUNS=0
gql_run_at() { # gql_run_at <cwd> <args…> — no implicit --store (store-resolution cases)
  # TMPDIR is pinned to a FRESH dir per call: the runner's state dir (fallback note, store-engine
  # skip mark, CLI-version cache) lives under it, and an ambient TMPDIR would carry that state
  # across cases and across suite runs — G1 only proves anything while an execute is still tried.
  # Cases that need shared state pass GQL_TMPDIR; GQL_LOG collects the shopify argv log,
  # GQL_TOKEN="" drops the env token so the --env file is read. All three are one-shot
  # (bash restores an assignment prefix when the function returns).
  GQL_RUNS=$((GQL_RUNS + 1))
  local cwd="$1"; shift
  local td="${GQL_TMPDIR:-}"
  if [ -z "$td" ]; then td="$TMP/gqltmp-$GQL_RUNS"; mkdir -p "$td"; fi
  (cd "$cwd" && PATH="$SHIM:$PATH" TMPDIR="$td" SHOPIFY_LOG="${GQL_LOG:-/dev/null}" \
     SHOPIFY_ADMIN_TOKEN="${GQL_TOKEN-test-token}" "$BASH_BIN" "$GQL" "$@")
}
run_gql() { # runs the real script with shims; args pass through
  gql_run_at "$GQLDIR" --store test-store "$@"
}
gql_state() { printf '%s/fe-gql-%s' "$1" "$(id -u)"; }   # the runner's per-user state dir

# G1 (bug): a mutation whose execute was attempted and failed must NOT fall back
rc=0; M="$TMP/m1"; CURL_MARKER="$M" FAKE_EXEC_MODE=garbage \
  run_gql --query mutation.graphql >"$O" 2>"$E" || rc=$?
assert G1-mutation-no-fallback 3 "$rc" "$E" "store_execute_failed_mutation"
if [ ! -f "$M" ]; then ok; else bad G1b-curl-untouched "token engine WAS invoked after a failed mutation execute"; fi

# G2: a query in the same situation still falls back (availability failure)
rc=0; M="$TMP/m2"; CURL_MARKER="$M" FAKE_EXEC_MODE=garbage \
  run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -f "$M" ]; then ok; else bad G2-query-fallback "rc=$rc out=$(cat "$O")"; fi

# G3 (bug): non-2xx HTTP exits non-zero with error=http_<code>, body off stdout
rc=0; M="$TMP/m3"; CURL_MARKER="$M" FAKE_HTTP=401 FAKE_HTTP_BODY='<html>unauthorized</html>' \
  run_gql --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
assert G3-http-401 5 "$rc" "$E" "error=http_401"
if [ ! -s "$O" ]; then ok; else bad G3b-stdout-clean "HTML body leaked to stdout: $(cat "$O")"; fi

# G4: auth-missing is a PRE-execution failure — mutations may still fall back
rc=0; M="$TMP/m4"; CURL_MARKER="$M" FAKE_EXEC_MODE=noauth \
  run_gql --query mutation.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -f "$M" ]; then ok; else bad G4-noauth-fallback "rc=$rc out=$(cat "$O")"; fi

# G5 (bug): --variables-file reaches the request body
rc=0; M="$TMP/m5"; CURL_MARKER="$M" \
  run_gql --engine token --query query.graphql --variables-file vars.json >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"variables":{"k":"v"}' "$M.body"; then ok; else bad G5-variables-file "rc=$rc body=$(cat "$M.body" 2>/dev/null)"; fi

# G6: --variables and --variables-file together are refused
rc=0; run_gql --query query.graphql --variables '{}' --variables-file vars.json >"$O" 2>"$E" || rc=$?
assert G6-conflicting-flags 2 "$rc" "$E" "error=conflicting_flags"

# ---- 2026-07 token audit: --out summary + fallback-note quieting ----

# G7: --out swaps the envelope for a summary line; the file holds the envelope
rc=0; run_gql --engine token --query query.graphql --out "$TMP/env7.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^ok=1 bytes=[0-9]* out=.*errors=none' "$O" \
   && ! grep -q '"data"' "$O" && grep -q '"data"' "$TMP/env7.json"; then ok
else bad G7-out-summary "rc=$rc out=$(cat "$O")"; fi

# G8: a GraphQL-errors envelope under --out carries the first error's head in the summary
rc=0; FAKE_HTTP_BODY='{"errors":[{"message":"Field xyz is missing on Shop"}]}' \
  run_gql --engine token --query query.graphql --out "$TMP/env8.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'errors=Field xyz is missing' "$O"; then ok
else bad G8-out-errors-head "rc=$rc out=$(cat "$O")"; fi

# G9: an unwritable --out path is a hard stop, not a silent success
rc=0; run_gql --engine token --query query.graphql --out "$TMP/no/such/dir/x.json" >"$O" 2>"$E" || rc=$?
assert G9-out-write-failed 5 "$rc" "$E" "error=out_write_failed"

# G10: the store engine's wrapped envelope also lands in --out
rc=0; FAKE_EXEC_MODE=ok run_gql --query query.graphql --out "$TMP/env10.json" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^ok=1 ' "$O" && grep -q '"data":{"ok":true}' "$TMP/env10.json"; then ok
else bad G10-store-out "rc=$rc out=$(cat "$O") file=$(cat "$TMP/env10.json" 2>/dev/null)"; fi

# G11: the fallback note prints in full once per store, then shortens to note=engine=token
QT="$TMP/quiet-tmpdir"; mkdir -p "$QT"
rc=0; GQL_TMPDIR="$QT" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
assert G11-first-run-full 0 "$rc" "$E" "store_execute unavailable"
rc=0; GQL_TMPDIR="$QT" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'note=engine=token' "$E" && ! grep -q 'store_execute unavailable' "$E"; then ok
else bad G11b-second-run-short "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# G12: SHOPIFY_ADMIN_GQL_QUIET forces the short note even on a first run
QT2="$TMP/quiet-tmpdir2"; mkdir -p "$QT2"
rc=0; GQL_TMPDIR="$QT2" SHOPIFY_ADMIN_GQL_QUIET=1 run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'note=engine=token' "$E" && ! grep -q 'store_execute unavailable' "$E"; then ok
else bad G12-quiet-env "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# G12b: QUIET=0 means OFF — the first-run full note (with the store-auth remediation) prints
QT3="$TMP/quiet-tmpdir3"; mkdir -p "$QT3"
rc=0; GQL_TMPDIR="$QT3" SHOPIFY_ADMIN_GQL_QUIET=0 run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
assert G12b-quiet-zero-off 0 "$rc" "$E" "store_execute unavailable"

# G13: --out pointing at an existing directory is a clean hard stop, not a stray cp + wc abort
mkdir -p "$TMP/outdir"
rc=0; run_gql --engine token --query query.graphql --out "$TMP/outdir" >"$O" 2>"$E" || rc=$?
assert G13-out-is-dir 5 "$rc" "$E" "error=out_write_failed"

# ---- 2026-07 deep review: dotenv token hygiene, private state dir, probe caching ----

ENVD="$TMP/gqlenv"; mkdir -p "$ENVD"
printf 'OTHER=1\nSHOPIFY_ADMIN_TOKEN=shpat_clean123 # prod admin api, read_themes\n' > "$ENVD/comment.env"
printf 'SHOPIFY_ADMIN_TOKEN="shpat_clean123"\r\n' > "$ENVD/crlf.env"
printf 'export SHOPIFY_ADMIN_TOKEN="shpat_clean123"\n' > "$ENVD/export.env"
printf 'SHOPIFY_ADMIN_TOKEN=notatoken\n' > "$ENVD/shape.env"
printf '# SHOPIFY_ADMIN_TOKEN=shpat_commented\nSHOPIFY_ADMIN_TOKEN=shpat_first\nSHOPIFY_ADMIN_TOKEN=shpat_last\n' > "$ENVD/dupe.env"
# the token reaches curl only through the private config file — assert on that exact line
hdr_is() { grep -qx "header = \"X-Shopify-Access-Token: $1\"" "$2" 2>/dev/null; }

# G14 (bug): a trailing dotenv comment rode into the auth header and came back as an opaque 401
rc=0; M="$TMP/m14"; CURL_MARKER="$M" GQL_TOKEN="" \
  run_gql --engine token --query query.graphql --env "$ENVD/comment.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is shpat_clean123 "$M.hdr"; then ok
else bad G14-token-inline-comment "rc=$rc hdr=$(head -c 160 "$M.hdr" 2>/dev/null)"; fi

# G15 (bug): a CRLF file defeated `s/"$//`, so the CR *and* the closing quote reached the header
rc=0; M="$TMP/m15"; CURL_MARKER="$M" GQL_TOKEN="" \
  run_gql --engine token --query query.graphql --env "$ENVD/crlf.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is shpat_clean123 "$M.hdr"; then ok
else bad G15-token-crlf-quoted "rc=$rc hdr=$(od -c "$M.hdr" 2>/dev/null | head -2 | tr '\n' ' ')"; fi

# G16 (bug): `export KEY=` is a legal dotenv line the anchored matcher missed entirely
rc=0; M="$TMP/m16"; CURL_MARKER="$M" GQL_TOKEN="" \
  run_gql --engine token --query query.graphql --env "$ENVD/export.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is shpat_clean123 "$M.hdr"; then ok
else bad G16-token-export-prefix "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G-env-subdir (bug): the default --env was ./.env, so a run from .claude/tasks/<id>/ missed the
# repo's .env and asked for a token that was there all along — the git toplevel's .env is the default
ER="$TMP/gqlenvrepo"; mkdir -p "$ER/.claude/tasks/ABC-1"; git -C "$ER" init -q
cp "$GQLDIR/query.graphql" "$ER/.claude/tasks/ABC-1/"
printf 'SHOPIFY_ADMIN_TOKEN=shpat_subdir123\n' > "$ER/.env"
rc=0; M="$TMP/m-envsub"; CURL_MARKER="$M" GQL_TOKEN="" \
  gql_run_at "$ER/.claude/tasks/ABC-1" --store test-store --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is shpat_subdir123 "$M.hdr" && ! grep -q 'set SHOPIFY_ADMIN_TOKEN' "$E"; then ok
else bad G-env-subdir "rc=$rc err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
rm -f "$ER/.env"
# G-env-own-subdir: a cwd below the toplevel with its own .env (a theme in a monorepo) and none at
# the toplevel — the cwd's .env still wins
mkdir -p "$ER/theme"; cp "$GQLDIR/query.graphql" "$ER/theme/"
printf 'SHOPIFY_ADMIN_TOKEN=shpat_ownsub123\n' > "$ER/theme/.env"
rc=0; M="$TMP/m-envown"; CURL_MARKER="$M" GQL_TOKEN="" \
  gql_run_at "$ER/theme" --store test-store --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is shpat_ownsub123 "$M.hdr"; then ok
else bad G-env-own-subdir "rc=$rc err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
rm -f "$ER/theme/.env"

# G17: a dotenv value that is not shpat_/shpca_ fails loudly instead of buying a 401 round trip
rc=0; M="$TMP/m17"; CURL_MARKER="$M" GQL_TOKEN="" \
  run_gql --engine token --query query.graphql --env "$ENVD/shape.env" >"$O" 2>"$E" || rc=$?
assert G17-token-bad-shape 3 "$rc" "$E" "error=invalid_admin_token"
if [ ! -f "$M" ]; then ok; else bad G17b-no-request "a malformed token still hit the network"; fi

# G18: $SHOPIFY_ADMIN_TOKEN stays the escape hatch — no shape gate on an explicit export
rc=0; M="$TMP/m18"; CURL_MARKER="$M" \
  run_gql --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is test-token "$M.hdr"; then ok
else bad G18-env-token-escape-hatch "rc=$rc hdr=$(head -c 160 "$M.hdr" 2>/dev/null)"; fi

# G18b: a newline in the token would inject a second curl directive — refused before curl runs
rc=0; M="$TMP/m18b"; CURL_MARKER="$M" GQL_TOKEN="$(printf 'shpat_x\nheader = "X-Evil: 1"')" \
  run_gql --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
assert G18b-token-injection-refused 3 "$rc" "$E" "error=invalid_admin_token"
if [ ! -f "$M" ]; then ok; else bad G18c-injection-no-request "curl ran with an injected config"; fi

# G18d: last assignment wins, a commented-out line never does
rc=0; M="$TMP/m18d"; CURL_MARKER="$M" GQL_TOKEN="" \
  run_gql --engine token --query query.graphql --env "$ENVD/dupe.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is shpat_last "$M.hdr"; then ok
else bad G18d-token-last-wins "rc=$rc hdr=$(head -c 160 "$M.hdr" 2>/dev/null)"; fi

# GNU mktemp semantics on every host: a bare `mktemp` lands in $TMPDIR as tmp.XXXXXXXXXX. BSD mktemp
# on macOS ignores TMPDIR (it uses the per-user /var/folders dir), so without this shim a flat file
# the runner leaves behind never shows up in the case's TMPDIR there and only Linux CI catches it.
GNUSHIM="$TMP/gnu-mktemp"; mkdir -p "$GNUSHIM"
REAL_MKTEMP="$(command -v mktemp)"
cat > "$GNUSHIM/mktemp" <<FAKE
#!/usr/bin/env bash
if [ \$# -eq 0 ]; then exec "$REAL_MKTEMP" "\${TMPDIR:-/tmp}/tmp.XXXXXXXXXX"; fi
exec "$REAL_MKTEMP" "\$@"
FAKE
chmod +x "$GNUSHIM/mktemp"

# G19 (bug): the marker is a guessable path in a shared /tmp — state moves into a 0700 per-user dir
QT4="$TMP/state-tmpdir"; mkdir -p "$QT4"
rc=0; PATH="$GNUSHIM:$PATH" GQL_TMPDIR="$QT4" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
SD="$(gql_state "$QT4")"
if [ "$rc" -eq 0 ] && [ -d "$SD" ] && [ "$(ls -ld "$SD" | cut -c1-10)" = "drwx------" ]; then ok
else bad G19-state-dir-0700 "rc=$rc mode=$(ls -ld "$SD" 2>&1 | cut -c1-10)"; fi
stray="$(find "$QT4" -maxdepth 1 -type f 2>/dev/null | head -3)"
if [ -z "$stray" ]; then ok; else bad G19b-no-flat-marker "loose state in TMPDIR: $stray"; fi

# G19c: the failed execute's kept log= lives in the 0700 state dir, holds the CLI's raw output, and
# the run leaves no flat file (log, out/err) at depth 1 of TMPDIR
QT4C="$TMP/state-tmpdir-log"; mkdir -p "$QT4C"
rc=0; PATH="$GNUSHIM:$PATH" GQL_TMPDIR="$QT4C" FAKE_EXEC_MODE=garbage \
  run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
lf="$(grep -o 'log=/[^ )]*' "$E" | head -1 | cut -d= -f2)"
SDC="$(gql_state "$QT4C")"
if [ "$rc" -eq 0 ] && [ -n "$lf" ] && [ -f "$lf" ] && [ "$(dirname "$lf")" = "$SDC" ] \
   && grep -q 'unexpected CLI crash output' "$lf"; then ok
else bad G19c-store-log-in-state-dir "rc=$rc log=$lf sd=$SDC err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
stray="$(find "$QT4C" -maxdepth 1 -type f 2>/dev/null | head -3)"
if [ -z "$stray" ]; then ok; else bad G19d-no-flat-store-log "loose files in TMPDIR: $stray"; fi

# G20: a DANGLING symlink at the state-dir path — pins the weaker half only: no write lands through
# the link and the run still succeeds uncached rather than dying (on BSD `mkdir -p` fails on the
# dangling target before the guard is even consulted; G36's existing-dir variant exercises the guard)
QT5="$TMP/state-symlink"; mkdir -p "$QT5"
ln -s "$TMP/evil-target" "$(gql_state "$QT5")"
rc=0; GQL_TMPDIR="$QT5" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ ! -e "$TMP/evil-target" ]; then ok
else bad G20-symlinked-state-dir "rc=$rc target=$([ -e "$TMP/evil-target" ] && echo created || echo absent)"; fi

# G21 (perf pin): once the store engine is known-unavailable here via a STICKY verdict (no stored
# store auth — an unrecognized execute crash is NOT sticky, see G40), the second call skips the
# whole probe (`shopify version` ~1.5 s + a doomed `store execute`) with byte-identical output
QT6="$TMP/probe-tmpdir"; mkdir -p "$QT6"; L1="$TMP/sl1"; L2="$TMP/sl2"; : > "$L1"; : > "$L2"
cold_rc=0; GQL_TMPDIR="$QT6" GQL_LOG="$L1" FAKE_EXEC_MODE=noauth run_gql --query query.graphql >"$TMP/cold.out" 2>"$E" || cold_rc=$?
rc=0; GQL_TMPDIR="$QT6" GQL_LOG="$L2" FAKE_EXEC_MODE=noauth run_gql --query query.graphql >"$TMP/warm.out" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$cold_rc" -eq 0 ] && cmp -s "$TMP/cold.out" "$TMP/warm.out"; then ok
else bad G21-warm-cache-same-output "cold_rc=$cold_rc warm_rc=$rc"; fi
if [ "$(grep -c . "$L1")" -eq 2 ] && [ "$(grep -c . "$L2")" -eq 0 ]; then ok
else bad G21b-warm-cache-no-probe "cold=[$(tr '\n' ';' < "$L1")] warm=[$(tr '\n' ';' < "$L2")]"; fi

# G22: --engine store must ignore the skip mark (still attempt + report) while reusing the
# cached version probe
QT7="$TMP/probe-store"; mkdir -p "$QT7"
rc=0; GQL_TMPDIR="$QT7" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
L4="$TMP/sl4"; : > "$L4"
rc=0; GQL_TMPDIR="$QT7" GQL_LOG="$L4" run_gql --engine store --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -q 'error=store_execute_failed ' "$E" \
   && [ "$(grep -c 'store execute' "$L4")" -eq 1 ] && [ "$(grep -c '^version' "$L4")" -eq 0 ]; then ok
else bad G22-engine-store-ignores-skip "rc=$rc err=$(head -c 120 "$E" | tr '\n' ' ') calls=[$(tr '\n' ';' < "$L4")]"; fi

# G22b: no `shopify` on PATH names the condition the way theme-json does — store engine: the key
# alone; auto with no token: the token engine's verdict AND the key; auto with a token: no CLI error
GNOSHOP="$TMP/gql-noshop"
path_without "$GNOSHOP" shopify \
  jq perl mktemp cmp cat sed tr wc grep awk dirname basename mkdir head tail cut id date stat chmod rm touch bash ls sort od
ln -sf "$SHIM/curl" "$GNOSHOP/curl"
gql_noshop() { (cd "$GQLDIR" && PATH="$GNOSHOP" TMPDIR="$(mktemp -d "$TMP/gqlns.XXXX")" "$BASH_BIN" "$GQL" --store test-store "$@"); }
rc=0; SHOPIFY_ADMIN_TOKEN=test-token gql_noshop --engine store --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -qx 'error=shopify_cli_not_found' "$E" && ! grep -q 'store_execute_failed' "$E"; then ok
else bad G22b-store-no-cli-key "rc=$rc err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
rc=0; SHOPIFY_ADMIN_TOKEN="" gql_noshop --env "$GQLDIR/none.env" --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -qx 'error=no_admin_token' "$E" && grep -qx 'error=shopify_cli_not_found' "$E"; then ok
else bad G22c-auto-no-cli-no-token-both "rc=$rc err=$(head -c 300 "$E" | tr '\n' ' ')"; fi
rc=0; M="$TMP/m22d"; CURL_MARKER="$M" SHOPIFY_ADMIN_TOKEN=test-token gql_noshop --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$M" ] && grep -q '"ok":true' "$O" && ! grep -q 'error=' "$E"; then ok
else bad G22d-auto-no-cli-token-runs "rc=$rc curl=$([ -f "$M" ] && echo yes || echo no) err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# G23: a CLI upgraded in place (binary newer than the cache) re-probes the version
QT8="$TMP/probe-stale"; mkdir -p "$QT8"
rc=0; GQL_TMPDIR="$QT8" run_gql --engine store --query query.graphql >"$O" 2>"$E" || rc=$?
touch -t 203001010101 "$SHIM/shopify"
L5="$TMP/sl5"; : > "$L5"
rc=0; GQL_TMPDIR="$QT8" GQL_LOG="$L5" run_gql --engine store --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && [ "$(grep -c '^version' "$L5")" -eq 1 ]; then ok
else bad G23-stale-cache-reprobes "rc=$rc calls=[$(tr '\n' ';' < "$L5")]"; fi
touch "$SHIM/shopify"

# G24: FE_GQL_PROBE_CACHE=0 is the escape hatch — warm state is ignored, everything is re-probed
QT9="$TMP/probe-off"; mkdir -p "$QT9"
rc=0; GQL_TMPDIR="$QT9" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
L6="$TMP/sl6"; : > "$L6"
rc=0; GQL_TMPDIR="$QT9" GQL_LOG="$L6" FE_GQL_PROBE_CACHE=0 \
  run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c '^version' "$L6")" -eq 1 ] && [ "$(grep -c 'store execute' "$L6")" -eq 1 ]; then ok
else bad G24-cache-disabled "rc=$rc calls=[$(tr '\n' ';' < "$L6")]"; fi

# G24b: an expired window re-probes; a corrupt state file is treated as absent, never as fatal
QT9b="$TMP/probe-expired"; mkdir -p "$QT9b"
rc=0; GQL_TMPDIR="$QT9b" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
SD9="$(gql_state "$QT9b")"
printf '1\nstale reason\n' > "$SD9/store-skip-test-store.myshopify.com"   # epoch 1970
printf '1 4.5.2\n%s\n' "$SHIM/shopify" > "$SD9/cli-version"
L6b="$TMP/sl6b"; : > "$L6b"
rc=0; GQL_TMPDIR="$QT9b" GQL_LOG="$L6b" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c '^version' "$L6b")" -eq 1 ] && [ "$(grep -c 'store execute' "$L6b")" -eq 1 ]; then ok
else bad G24b-ttl-expiry-reprobes "rc=$rc calls=[$(tr '\n' ';' < "$L6b")]"; fi
printf 'not-a-timestamp\n' > "$SD9/store-skip-test-store.myshopify.com"
printf 'garbage\n' > "$SD9/cli-version"
L6c="$TMP/sl6c"; : > "$L6c"
rc=0; GQL_TMPDIR="$QT9b" GQL_LOG="$L6c" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ "$(grep -c '^version' "$L6c")" -eq 1 ]; then ok
else bad G24c-corrupt-state-ignored "rc=$rc out=$(head -c 80 "$O") calls=[$(tr '\n' ';' < "$L6c")]"; fi

# G25: a mutation whose execute was SKIPPED (never attempted) may fall back — the
# double-execution hazard of G1 only exists for an execute that actually ran. The mark comes
# from a sticky no-stored-auth verdict (an unrecognized crash writes no mark, G40)
QT10="$TMP/probe-mutation"; mkdir -p "$QT10"
rc=0; GQL_TMPDIR="$QT10" FAKE_EXEC_MODE=noauth run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
M="$TMP/m25"; L7="$TMP/sl7"; : > "$L7"
rc=0; GQL_TMPDIR="$QT10" GQL_LOG="$L7" CURL_MARKER="$M" \
  run_gql --query mutation.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -f "$M" ] \
   && [ "$(grep -c 'store execute' "$L7")" -eq 0 ]; then ok
else bad G25-skipped-mutation-falls-back "rc=$rc out=$(head -c 80 "$O") calls=[$(tr '\n' ';' < "$L7")]"; fi

# G26: the skip mark carries the original reason, so a first full note still explains itself
# even when the probe was skipped
QT11="$TMP/probe-reason"; mkdir -p "$QT11"
rc=0; GQL_TMPDIR="$QT11" FAKE_EXEC_MODE=noauth run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
rm -f "$(gql_state "$QT11")"/note-*
L8="$TMP/sl8"; : > "$L8"
rc=0; GQL_TMPDIR="$QT11" GQL_LOG="$L8" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'store_execute unavailable' "$E" \
   && grep -q 'no_store_auth' "$E" && [ "$(grep -c . "$L8")" -eq 0 ]; then ok
else bad G26-cached-reason-in-note "rc=$rc err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# G27 (pin): caching must not change the unparseable-version verdict, warm or cold
QT12="$TMP/probe-badver"; mkdir -p "$QT12"
rc=0; GQL_TMPDIR="$QT12" FAKE_VERSION=banana \
  run_gql --engine store --query query.graphql >"$O" 2>"$TMP/e27a" || rc=$?
a_rc=$rc; L9="$TMP/sl9"; : > "$L9"
rc=0; GQL_TMPDIR="$QT12" GQL_LOG="$L9" FAKE_VERSION=banana \
  run_gql --engine store --query query.graphql >"$O" 2>"$TMP/e27b" || rc=$?
if [ "$a_rc" -eq 3 ] && [ "$rc" -eq 3 ] && cmp -s "$TMP/e27a" "$TMP/e27b" \
   && grep -q "unparseable shopify CLI version 'banana'" "$TMP/e27b" \
   && [ "$(grep -c '^version' "$L9")" -eq 0 ]; then ok
else bad G27-unparseable-version-cached "a_rc=$a_rc b_rc=$rc err=$(head -c 160 "$TMP/e27b" | tr '\n' ' ')"; fi

# G28 (bug): a single-quoted store= in the toml became the literal domain `'acme-dev'.myshopify.com`
TD1="$TMP/gqltoml1"; mkdir -p "$TD1"; cp "$GQLDIR/query.graphql" "$TD1/"
printf "[environments.development]\nstore = 'acme-dev'\n" > "$TD1/shopify.theme.toml"
rc=0; FAKE_HTTP=401 gql_run_at "$TD1" --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'url=https://acme-dev.myshopify.com/admin/' "$E"; then ok
else bad G28-toml-single-quoted-store "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G29 (pin): bare and double-quoted values keep working, trailing comment dropped either way
TD2="$TMP/gqltoml2"; mkdir -p "$TD2"; cp "$GQLDIR/query.graphql" "$TD2/"
printf '[environments.development]\nstore = acme-dev.myshopify.com   # was "acme-legacy"\n' > "$TD2/shopify.theme.toml"
rc=0; FAKE_HTTP=401 gql_run_at "$TD2" --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'url=https://acme-dev.myshopify.com/admin/' "$E"; then ok
else bad G29-toml-bare-store "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
printf '[environments.development]\nstore = "acme-dev"  # keep\n' > "$TD2/shopify.theme.toml"
rc=0; FAKE_HTTP=401 gql_run_at "$TD2" --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'url=https://acme-dev.myshopify.com/admin/' "$E"; then ok
else bad G29b-toml-quoted-store "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G48 (bug): the runner's toml read is block-scoped too — a file-ordered `store=` sent the query to
# whichever environment happened to be listed first, which in a real config is production
TD48="$TMP/gqltoml48"; mkdir -p "$TD48"; cp "$GQLDIR/query.graphql" "$TD48/"
printf '[environments.production]\nstore = "store-a"\n\n[environments.dev]\nstore = "store-b"\n' > "$TD48/shopify.theme.toml"
rc=0; FAKE_HTTP=401 gql_run_at "$TD48" --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'url=https://store-b.myshopify.com/admin/' "$E"; then ok
else bad G48-toml-block-store "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
rc=0; FAKE_HTTP=401 SHOPIFY_FLAG_ENVIRONMENT=production \
  gql_run_at "$TD48" --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'url=https://store-a.myshopify.com/admin/' "$E"; then ok
else bad G48b-flag-environment "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G48c (blocker): different stores, none of the blocks named dev/development — refused before the
# request, since neither answer can be shown to be the one the developer meant
TD48C="$TMP/gqltoml48c"; mkdir -p "$TD48C"; cp "$GQLDIR/query.graphql" "$TD48C/"
printf '[environments.production]\nstore = "store-a"\n\n[environments.staging]\nstore = "store-c"\n' > "$TD48C/shopify.theme.toml"
rc=0; M="$TMP/m48c"; rm -f "$M"; CURL_MARKER="$M" \
  gql_run_at "$TD48C" --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
assert G48c-gql-ambiguous-env 2 "$rc" "$E" "error=ambiguous_env envs=production staging"
if [ ! -f "$M" ]; then ok; else bad G48d-gql-ambiguous-no-request "a query went out on a guessed store"; fi
# G48e: --store is the escape hatch the message names — the toml is not consulted at all then
rc=0; gql_run_at "$TD48C" --engine token --store store-c --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O"; then ok
else bad G48e-store-flag-bypasses-toml "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G50 (bug): the runner's own toml lookup is the shared walk too — theme-json's gql engine calls it
# from the same persisted cwd, so from `.claude/tasks/<id>/tmp` it has to reach the checkout's toml
TD50="$TMP/gqltoml50"; mkdir -p "$TD50/.claude/tasks/ABC-1/tmp"; git -C "$TD50" init -q 2>/dev/null
cp "$GQLDIR/query.graphql" "$TD50/.claude/tasks/ABC-1/tmp/"
printf '[environments.development]\nstore = "acme-root"\n' > "$TD50/shopify.theme.toml"
rc=0; FAKE_HTTP=401 gql_run_at "$TD50/.claude/tasks/ABC-1/tmp" --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'url=https://acme-root.myshopify.com/admin/' "$E"; then ok
else bad G50-toml-from-task-subdir "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G51 (bug): the fallback note embedded the CLI's raw output — a host hint tag and NDJSON progress
# events. It now carries ONE reason code read from that output, and the raw text sits at log=
rc=0; FAKE_EXEC_MODE=hintnoise run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
LG="$(sed -n 's/.* log=\([^ ]*\)$/\1/p' "$E" | head -1)"
if [ "$rc" -eq 0 ] && grep -q '^note=store_execute unavailable — falling back to the admin-token engine (no_store_auth) log=' "$E" \
   && ! grep -q 'claude-code-hint\|"type"' "$E" \
   && [ -n "$LG" ] && grep -q 'claude-code-hint' "$LG"; then ok
else bad G51-note-short-reason "rc=$rc err=$(head -c 300 "$E" | tr '\n' ' ') log=$LG"; fi
for m in denied:access_denied nostore:store_not_found garbage:cli_error; do
  rc=0; FAKE_EXEC_MODE="${m%%:*}" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
  if [ "$rc" -eq 0 ] && grep -q "^note=store_execute unavailable .*(${m#*:}) log=" "$E" \
     && ! grep -q 'Access denied for\|Couldn.t find\|unexpected CLI crash' "$E"; then ok
  else bad "G51b-reason[${m#*:}]" "rc=$rc err=$(head -c 240 "$E" | tr '\n' ' ')"; fi
done
# G51c: with no admin token either, the refusal's hint names the store engine's reason and the next step
rc=0; FAKE_EXEC_MODE=hintnoise GQL_TOKEN="" run_gql --query query.graphql --env "$GQLDIR/none.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -qx 'error=no_admin_token' "$E" \
   && grep -q '^hint=store engine: no_store_auth (log=[^)]*) — next step: log the store engine in once: `shopify store auth --store test-store.myshopify.com --scopes <scopes>`.*, OR set SHOPIFY_ADMIN_TOKEN' "$E" \
   && ! grep -q 'claude-code-hint' "$E"; then ok
else bad G51c-no-token-hint-next-step "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi
rc=0; FAKE_EXEC_MODE=denied GQL_TOKEN="" run_gql --query query.graphql --env "$GQLDIR/none.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -q '^hint=store engine: access_denied .*--scopes <existing>,<missing>' "$E"; then ok
else bad G51d-no-token-hint-access-denied "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi
rc=0; GQL_TOKEN="" run_gql --engine token --query query.graphql --env "$GQLDIR/none.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 3 ] && grep -q '^hint=store engine: not tried (--engine token) — next step: use the store engine' "$E"; then ok
else bad G51e-no-token-hint-token-engine "rc=$rc err=$(head -c 400 "$E" | tr '\n' ' ')"; fi

# G30: a store value that cannot be a myshopify handle is refused before any request
rc=0; M="$TMP/m30"; CURL_MARKER="$M" \
  gql_run_at "$GQLDIR" --engine token --store "store = 'x'" --query query.graphql >"$O" 2>"$E" || rc=$?
assert G30-bad-store-refused 2 "$rc" "$E" "error=invalid_store"
if [ ! -f "$M" ]; then ok; else bad G30b-no-request "a garbage store still hit the network"; fi

# G31 (bug): `shopify --store` documents the https:// URL form as valid, and real tomls carry it —
# the handle gate must normalize it, not refuse a supported config
rc=0; gql_run_at "$GQLDIR" --engine token --store "https://acme-dev.myshopify.com/" \
  --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O"; then ok
else bad G31-store-url-form "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
rc=0; FAKE_HTTP=401 gql_run_at "$GQLDIR" --engine token --store "https://acme-dev.myshopify.com" \
  --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 5 ] && grep -q 'url=https://acme-dev.myshopify.com/admin/' "$E"; then ok
else bad G31b-store-url-domain "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G32 (bug): the skip mark records a MACHINE verdict. A per-CALL skip — here an oversized variables
# payload, which every `theme-json.sh set` of a real settings_data.json triggers — must not pin the
# store engine for later calls: that call said nothing about the store, and the engine still works.
QT13="$TMP/probe-percall"; mkdir -p "$QT13"
BIGV="$TMP/bigvars.json"
node -e 'const o={};for(let i=0;i<3000;i++)o["k"+i]="v".repeat(40);require("fs").writeFileSync(process.argv[1],JSON.stringify(o))' "$BIGV"
rc=0; GQL_TMPDIR="$QT13" FAKE_EXEC_MODE=ok \
  run_gql --query query.graphql --variables-file "$BIGV" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'variables too large' "$E" \
   && [ ! -f "$(gql_state "$QT13")/store-skip-test-store.myshopify.com" ]; then ok
else bad G32-percall-skip-not-recorded "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ') mark=$(ls "$(gql_state "$QT13")" | tr '\n' ' ')"; fi
L10="$TMP/sl10"; : > "$L10"
rc=0; GQL_TMPDIR="$QT13" GQL_LOG="$L10" FAKE_EXEC_MODE=ok \
  run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"data":{"ok":true}' "$O" && [ "$(grep -c 'store execute' "$L10")" -eq 1 ]; then ok
else bad G32b-store-engine-still-used "rc=$rc out=$(head -c 100 "$O") calls=[$(tr '\n' ';' < "$L10")]"; fi

# G33 (bug): the TTL is an expiry, not a sliding window — a call SERVED FROM the mark must not
# re-stamp it, or the verdict never ages out on a machine that runs the runner at least once per TTL
# (and the stored reason grows one "(cached — …)" suffix per call, which the next full note prints).
QT14="$TMP/probe-slide"; mkdir -p "$QT14"
rc=0; GQL_TMPDIR="$QT14" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
SD14="$(gql_state "$QT14")/store-skip-test-store.myshopify.com"
planted=$(( $(date +%s) - 21300 ))
printf '%s\nunexpected CLI crash output\n' "$planted" > "$SD14"
for _ in 1 2 3; do GQL_TMPDIR="$QT14" run_gql --query query.graphql >"$O" 2>"$E" || true; done
if [ "$(head -1 "$SD14")" = "$planted" ]; then ok
else bad G33-skip-mark-not-slid "ts moved $planted -> $(head -1 "$SD14")"; fi
if [ "$(grep -c 'cached — ' "$SD14")" -eq 0 ]; then ok
else bad G33b-reason-accretion "stored reason: $(sed -n 2p "$SD14" | head -c 200)"; fi

# G34: a legacy private-app admin password (shppa_) is a valid X-Shopify-Access-Token — the file
# shape gate catches a typo/placeholder (G17), not a token vintage
printf 'SHOPIFY_ADMIN_TOKEN=shppa_legacyprivateapp\n' > "$ENVD/legacy.env"
rc=0; M="$TMP/m34"; CURL_MARKER="$M" GQL_TOKEN="" \
  run_gql --engine token --query query.graphql --env "$ENVD/legacy.env" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is shppa_legacyprivateapp "$M.hdr"; then ok
else bad G34-legacy-token-shape "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G34b: the charset gate exists to stop a quote/newline breaking out into a second curl directive
# (G18b) — base64-ish characters cannot, and $SHOPIFY_ADMIN_TOKEN is documented as the escape hatch
# for a non-standard credential, so they must reach the header
rc=0; M="$TMP/m34b"; CURL_MARKER="$M" GQL_TOKEN='abcd+/==' \
  run_gql --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && hdr_is 'abcd+/==' "$M.hdr"; then ok
else bad G34b-base64-token "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G35: the state dir must be 0700 and this uid's before a single byte of state is read or written —
# a pre-existing world-writable dir at the (predictable) path is tightened first. The cross-uid half
# of the guard (`[ -O ]`) cannot be simulated with one uid.
QT15="$TMP/state-loose"; mkdir -p "$QT15"
mkdir -p -m 777 "$(gql_state "$QT15")"
rc=0; GQL_TMPDIR="$QT15" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(ls -ld "$(gql_state "$QT15")" | cut -c1-10)" = "drwx------" ]; then ok
else bad G35-loose-state-dir-tightened "rc=$rc mode=$(ls -ld "$(gql_state "$QT15")" | cut -c1-10)"; fi

# G36 (bug): the state-dir symlink guard, pointed at an EXISTING directory — the shape that actually
# reaches the `[ -L ]` guard. (A dangling target never gets there: `mkdir -p` fails on it first on
# BSD, which is why G20 can only pin the weaker no-write/no-crash half.)
QT16="$TMP/state-symlink-dir"; mkdir -p "$QT16" "$TMP/symlink-target"
ln -s "$TMP/symlink-target" "$(gql_state "$QT16")"
rc=0; GQL_TMPDIR="$QT16" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -z "$(ls -A "$TMP/symlink-target")" ] \
   && [ "$(ls -ld "$TMP/symlink-target" | cut -c1-10)" != "drwx------" ]; then ok
else bad G36-symlink-to-dir "rc=$rc left=$(ls -A "$TMP/symlink-target" | tr '\n' ' ') mode=$(ls -ld "$TMP/symlink-target" | cut -c1-10)"; fi

# G37 (bug): a planted fifo at a state path blocks the run forever when the write is a plain
# redirect and the read is unguarded — with the 2>/dev/null swallowing the reason. The atomic
# temp+`mv` write and the `[ ! -L ]` read guards are what keep this bounded. The harness runs the
# case under a wall-clock cap (gql_bounded) and kill_tree kills
# the whole descendant tree, so a REGRESSION here fails the case instead of leaving a process blocked
# on the fifo forever — which would hang this suite (and anything reading its output) rather than
# report anything
kill_tree() { local p="$1" c
  for c in $(pgrep -P "$p" 2>/dev/null); do kill_tree "$c"; done
  kill -9 "$p" 2>/dev/null || true
}
gql_bounded() { # gql_bounded <seconds> <args…> — 0 = finished in time, 1 = still running
  local limit="$1"; shift
  ( run_gql "$@" >"$O" 2>"$E" ) & local p=$! i=0
  while kill -0 "$p" 2>/dev/null && [ "$i" -lt $((limit * 10)) ]; do sleep 0.1; i=$((i + 1)); done
  if kill -0 "$p" 2>/dev/null; then kill_tree "$p"; wait "$p" 2>/dev/null; return 1; fi
  wait "$p" 2>/dev/null; return 0
}
QT17="$TMP/state-fifo"; mkdir -p "$(gql_state "$QT17")"
mkfifo "$(gql_state "$QT17")/note-test-store.myshopify.com"
if GQL_TMPDIR="$QT17" gql_bounded 6 --query query.graphql; then ok
else bad G37-fifo-no-hang "the run blocked on a planted fifo"; fi
# A symlink at a state FILE path is never followed: not read THROUGH (a file someone else controls
# would otherwise dictate this run's engine verdict and CLI version) and not written through (a
# dangling one would create a file wherever it points).
QT18="$TMP/state-file-symlink"; mkdir -p "$(gql_state "$QT18")"
printf '%s\nplanted verdict\n' "$(date +%s)" > "$TMP/planted-verdict"
printf '%s 9.9.9\n%s\n' "$(date +%s)" "$SHIM/shopify" > "$TMP/planted-version"
ln -s "$TMP/planted-verdict" "$(gql_state "$QT18")/store-skip-test-store.myshopify.com"
ln -s "$TMP/planted-version" "$(gql_state "$QT18")/cli-version"
ln -s "$TMP/planted-target" "$(gql_state "$QT18")/note-test-store.myshopify.com"
L11="$TMP/sl11"; : > "$L11"
rc=0; GQL_TMPDIR="$QT18" GQL_LOG="$L11" run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$TMP/planted-target" ] \
   && [ "$(grep -c '^version' "$L11")" -eq 1 ] && [ "$(grep -c 'store execute' "$L11")" -eq 1 ] \
   && ! grep -q 'planted verdict' "$E" && [ "$(sed -n 2p "$TMP/planted-verdict")" = "planted verdict" ]; then ok
else bad G37b-state-file-symlink "rc=$rc planted=$([ -e "$TMP/planted-target" ] && echo created || echo absent) calls=[$(tr '\n' ';' < "$L11")] err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# G38 (pin): the version cache round-trips through `read`, which strips whitespace — so the live
# probe is trimmed the same way and a padded `shopify version` cannot make the warm call report a
# different reason than the cold one
QT19="$TMP/probe-padded"; mkdir -p "$QT19"
rc=0; GQL_TMPDIR="$QT19" FAKE_VERSION='  3.66.1' \
  run_gql --engine store --query query.graphql >"$O" 2>"$TMP/e38a" || rc=$?
a_rc=$rc
rc=0; GQL_TMPDIR="$QT19" FAKE_VERSION='  3.66.1' \
  run_gql --engine store --query query.graphql >"$O" 2>"$TMP/e38b" || rc=$?
if [ "$a_rc" -eq 3 ] && [ "$rc" -eq 3 ] && cmp -s "$TMP/e38a" "$TMP/e38b" \
   && grep -q 'has no `store execute`' "$TMP/e38a"; then ok
else bad G38-padded-version-cold-warm "a_rc=$a_rc b_rc=$rc cold=$(head -c 120 "$TMP/e38a") warm=$(head -c 120 "$TMP/e38b")"; fi

# G39 (pin): an empty version probe is never cached — not in cli-version AND not laundered into a
# sticky skip mark: a CLI that prints nothing today may print a version tomorrow, and either cache
# would pin the unparseable-version verdict for the TTL. Runs under --engine auto because
# --engine store exits before the mark-write and cannot catch the skip-mark half.
QT20="$TMP/probe-empty"; mkdir -p "$QT20"
rc=0; GQL_TMPDIR="$QT20" FAKE_VERSION= run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
cold_ver_cached=$([ -f "$(gql_state "$QT20")/cli-version" ] && echo yes || echo no)
cold_skip_cached=$([ -f "$(gql_state "$QT20")/store-skip-test-store.myshopify.com" ] && echo yes || echo no)
L39="$TMP/sl39"; : > "$L39"
rc2=0; GQL_TMPDIR="$QT20" GQL_LOG="$L39" run_gql --query query.graphql >"$O" 2>"$TMP/e39b" || rc2=$?
if [ "$rc" -eq 0 ] && grep -q "unparseable shopify CLI version ''" "$E" \
   && [ "$cold_ver_cached" = no ] && [ "$cold_skip_cached" = no ] \
   && [ "$(grep -c '^version' "$L39")" -eq 1 ]; then ok
else bad G39-empty-version-not-cached "rc=$rc rc2=$rc2 ver_cached=$cold_ver_cached skip_cached=$cold_skip_cached warm_calls=[$(tr '\n' ';' < "$L39")]"; fi

# G40 (bug): an execute that ran and failed for an UNRECOGNIZED reason (network drop, 5xx, crash)
# must NOT pin the store engine — the next call re-attempts and succeeds once the transient clears
QT21="$TMP/probe-transient"; mkdir -p "$QT21"
rc=0; GQL_TMPDIR="$QT21" FAKE_EXEC_MODE=garbage run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
L40="$TMP/sl40"; : > "$L40"
rc2=0; GQL_TMPDIR="$QT21" GQL_LOG="$L40" FAKE_EXEC_MODE=ok run_gql --query query.graphql >"$O" 2>"$TMP/e40b" || rc2=$?
if [ "$rc" -eq 0 ] \
   && [ ! -f "$(gql_state "$QT21")/store-skip-test-store.myshopify.com" ] \
   && [ "$rc2" -eq 0 ] && grep -q '"data":{"ok":true}' "$O" \
   && [ "$(grep -c 'store execute' "$L40")" -eq 1 ]; then ok
else bad G40-transient-execute-not-sticky "rc=$rc rc2=$rc2 mark=$([ -f "$(gql_state "$QT21")/store-skip-test-store.myshopify.com" ] && echo yes || echo no) out=$(head -c 80 "$O")"; fi

# G41: a warm call SERVED FROM the skip mark still names its escape hatch in the short note —
# the full note printed once long ago, and without the suffix FE_GQL_PROBE_CACHE=0 is unreachable
QT22="$TMP/probe-shortnote"; mkdir -p "$QT22"
rc=0; GQL_TMPDIR="$QT22" FAKE_EXEC_MODE=noauth run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
rc2=0; GQL_TMPDIR="$QT22" run_gql --query query.graphql >"$O" 2>"$TMP/e41" || rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] \
   && grep -q 'note=engine=token (store-skip cached — FE_GQL_PROBE_CACHE=0 re-probes)' "$TMP/e41"; then ok
else bad G41-cached-short-note-hint "rc=$rc rc2=$rc2 err=$(head -c 160 "$TMP/e41" | tr '\n' ' ')"; fi

# G42 (bug): the runner's own toml read — an unreadable-but-present toml is error=no_store, never
# raw awk noise killing the script under set -e with no error= line (same shape as T33)
UT42="$TMP/unreadable-g.toml"; printf 'store = "acme-dev"\n' > "$UT42"; chmod 000 "$UT42"
rc=0; TOML_PATH="$UT42" gql_run_at "$GQLDIR" --query query.graphql >"$O" 2>"$E" || rc=$?
chmod 644 "$UT42"
if [ "$rc" -eq 2 ] && grep -q 'error=no_store' "$E" && ! grep -qi "awk: can't open" "$E"; then ok
else bad G42-unreadable-toml-no-store "rc=$rc err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# G43: --operation on a multi-operation document — `store execute` has no operationName flag, so
# the runner hands it ONLY the named block plus every fragment; a query block carved out of a file
# that also holds a mutation must not be sent with --allow-mutations
L43="$TMP/sl43"; : > "$L43"; QF43="$TMP/qf43.graphql"; rm -f "$QF43"
rc=0; GQL_LOG="$L43" SHOPIFY_QF_SAVE="$QF43" FAKE_EXEC_MODE=ok \
  run_gql --query multi.graphql --operation FeA >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"data":{"ok":true}' "$O" \
   && [ "$(grep -c 'store execute' "$L43")" -eq 1 ] && ! grep -q -- '--allow-mutations' "$L43" \
   && grep -q '^query FeA' "$QF43" && grep -q '^fragment F on Shop' "$QF43" \
   && ! grep -q 'FeB' "$QF43" && ! grep -q 'mutation' "$QF43"; then ok
else bad G43-operation-extracted "rc=$rc out=$(head -c 80 "$O") log=$(tr '\n' ';' < "$L43") qf=$(tr '\n' ';' < "$QF43" 2>&1)"; fi
# G43b: a name the document does not define — the store engine steps aside with the reason and
# the token engine gets the WHOLE document (the Admin API takes operationName; the runner does not
# pass one, so the caller sees the same document the file holds)
L43b="$TMP/sl43b"; : > "$L43b"
rc=0; M="$TMP/m43b"; GQL_LOG="$L43b" CURL_MARKER="$M" FAKE_EXEC_MODE=ok \
  run_gql --query multi.graphql --operation Nope >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -f "$M" ] && ! grep -q 'store execute' "$L43b" \
   && grep -q "cannot isolate operation 'Nope'" "$E"; then ok
else bad G43b-operation-missing-falls-back "rc=$rc out=$(head -c 80 "$O") err=$(head -c 200 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L43b")"; fi
# G43c: the mutation block from the same document does get --allow-mutations (the detection
# runs on the EXTRACTED file, not the source document)
L43c="$TMP/sl43c"; : > "$L43c"
rc=0; GQL_LOG="$L43c" FAKE_EXEC_MODE=ok run_gql --query multi.graphql --operation FeB >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"data":{"ok":true}' "$O" && grep -q 'store execute.*--allow-mutations' "$L43c"; then ok
else bad G43c-operation-mutation-flag "rc=$rc out=$(head -c 80 "$O") log=$(tr '\n' ';' < "$L43c")"; fi

# G43d (bug): two operations on ONE line. The reader only recognized a declaration at the start of
# a line, so --operation matched neither and the WHOLE document — both operations — went to the
# store engine. The narrowed text now holds exactly the named one.
L43d="$TMP/sl43d"; : > "$L43d"; QF43D="$TMP/qf43d.graphql"; rm -f "$QF43D"
rc=0; GQL_LOG="$L43d" SHOPIFY_QF_SAVE="$QF43D" FAKE_EXEC_MODE=ok \
  run_gql --query oneline.graphql --operation FeOne >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c 'store execute' "$L43d")" -eq 1 ] \
   && [ "$(tr -d ' \n' < "$QF43D" 2>/dev/null)" = 'queryFeOne{shop{name}}' ]; then ok
else bad G43d-one-line-two-ops "rc=$rc qf=$(tr '\n' ';' < "$QF43D" 2>&1) log=$(tr '\n' ';' < "$L43d")"; fi
# G43e: the token engine is the one that CAN name an operation — it sends the whole document plus
# operationName, which is exactly why the store engine may step aside instead of guessing
rc=0; M="$TMP/m43e"; CURL_MARKER="$M" \
  run_gql --engine token --query oneline.graphql --operation FeOne >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"operationName":"FeOne"' "$M.body"; then ok
else bad G43e-token-operation-name "rc=$rc body=$(head -c 200 "$M.body" 2>/dev/null)"; fi
# G43f: a declaration whose name sits on the next line is still one declaration
L43f="$TMP/sl43f"; : > "$L43f"; QF43F="$TMP/qf43f.graphql"; rm -f "$QF43F"
rc=0; GQL_LOG="$L43f" SHOPIFY_QF_SAVE="$QF43F" FAKE_EXEC_MODE=ok \
  run_gql --query sig.graphql --operation FeSig >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c 'store execute' "$L43f")" -eq 1 ] \
   && [ "$(tr -d ' \n' < "$QF43F" 2>/dev/null)" = 'queryFeSig($id:ID!){node(id:$id){id}}' ]; then ok
else bad G43f-multiline-signature "rc=$rc qf=$(tr '\n' ';' < "$QF43F" 2>&1) log=$(tr '\n' ';' < "$L43f")"; fi
# G43g (bug): a } inside a "string" and a } inside a # comment moved the brace counter, so the
# extracted operation was cut off at the first of them — everything after it silently dropped,
# fragment included
QF43G="$TMP/qf43g.graphql"; rm -f "$QF43G"
rc=0; SHOPIFY_QF_SAVE="$QF43G" FAKE_EXEC_MODE=ok \
  run_gql --query noisy.graphql --operation FeNoisy >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'localization' "$QF43G" && grep -q '\.\.\.FeG' "$QF43G" \
   && grep -q '^fragment FeG on Shop' "$QF43G"; then ok
else bad G43g-braces-in-string-and-comment "rc=$rc qf=$(tr '\n' ';' < "$QF43G" 2>&1)"; fi
# G43h: several operations and NO --operation — the store engine cannot pick one, and sending the
# document whole would run every operation in it, so it steps aside before anything is sent
L43h="$TMP/sl43h"; : > "$L43h"
rc=0; M="$TMP/m43h"; GQL_LOG="$L43h" CURL_MARKER="$M" FAKE_EXEC_MODE=ok \
  run_gql --query multi.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -f "$M" ] && ! grep -q 'store execute' "$L43h" \
   && grep -q '2 operations found' "$E"; then ok
else bad G43h-multi-op-no-operation "rc=$rc err=$(head -c 200 "$E" | tr '\n' ' ') log=$(tr '\n' ';' < "$L43h")"; fi
# G43i: a """ block string is a shape the reader will not parse — it refuses instead of narrowing
# on a guess, and under --engine store that is a hard stop with nothing sent
L43i="$TMP/sl43i"; : > "$L43i"
rc=0; M="$TMP/m43i"; GQL_LOG="$L43i" CURL_MARKER="$M" FAKE_EXEC_MODE=ok \
  run_gql --engine store --query block.graphql --operation FeBlock >"$O" 2>"$E" || rc=$?
assert G43i-block-string-engine-store 3 "$rc" "$E" "error=store_execute_failed "
if ! grep -q 'store execute' "$L43i" && [ ! -f "$M" ] && grep -q 'block string' "$E"; then ok
else bad G43i-block-string-nothing-sent "log=$(tr '\n' ';' < "$L43i") curl=$([ -f "$M" ] && echo yes || echo no) err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G43j: the same document under --engine auto is a plain fallback — the token engine takes it
rc=0; M="$TMP/m43j"; CURL_MARKER="$M" FAKE_EXEC_MODE=ok \
  run_gql --query block.graphql --operation FeBlock >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -f "$M" ]; then ok
else bad G43j-block-string-falls-back "rc=$rc out=$(head -c 80 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G43k (pin): a single-operation document without --operation is handed over untouched — the
# original path on the argv, no temp copy, no --allow-mutations for a query
L43k="$TMP/sl43k"; : > "$L43k"
rc=0; GQL_LOG="$L43k" FAKE_EXEC_MODE=ok run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q -- '--query-file query.graphql ' "$L43k" \
   && ! grep -q -- '--allow-mutations' "$L43k"; then ok
else bad G43k-single-op-argv-unchanged "rc=$rc log=$(tr '\n' ';' < "$L43k")"; fi
# G43l: a directive between the operation name and its selection set is part of the declaration —
# refusing it would push a store-engine-only setup (no admin token at all) onto the token engine
QF43L="$TMP/qf43l.graphql"; rm -f "$QF43L"
rc=0; SHOPIFY_QF_SAVE="$QF43L" FAKE_EXEC_MODE=ok \
  run_gql --query directive.graphql --operation FeDir >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(tr -d ' \n' < "$QF43L" 2>/dev/null)" = 'queryFeDir@someDirective{shop{name}}' ]; then ok
else bad G43l-operation-directive "rc=$rc qf=$(tr '\n' ';' < "$QF43L" 2>&1) err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
# G43m (bug): the block-string refusal was raised off the RAW line, so a """ merely written inside
# a # comment condemned a document the reader can in fact read
L43m="$TMP/sl43m"; : > "$L43m"; QF43M="$TMP/qf43m.graphql"; rm -f "$QF43M"
rc=0; GQL_LOG="$L43m" SHOPIFY_QF_SAVE="$QF43M" FAKE_EXEC_MODE=ok \
  run_gql --query hashquotes.graphql --operation FeHash >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c 'store execute' "$L43m")" -eq 1 ] && ! grep -q 'block string' "$E" \
   && grep -q '^query FeHash' "$QF43M" && ! grep -q 'FeOther' "$QF43M"; then ok
else bad G43m-quotes-in-comment "rc=$rc qf=$(tr '\n' ';' < "$QF43M" 2>&1) err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G43n (bug): a shape the reader refuses is only a reason to step aside when something has to be
# NARROWED. With one operation and no --operation there is nothing to narrow, so the document goes
# over untouched — refusing it pushed a store-auth-only setup (no admin token at all) onto curl
L43n="$TMP/sl43n"; : > "$L43n"
rc=0; GQL_LOG="$L43n" FAKE_EXEC_MODE=ok run_gql --engine store --query block.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q -- '--query-file block.graphql ' "$L43n" \
   && ! grep -q -- '--allow-mutations' "$L43n"; then ok
else bad G43n-block-string-no-narrowing "rc=$rc log=$(tr '\n' ';' < "$L43n") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G43o: and when that unreadable document is a MUTATION the opt-in still has to be there — the
# kind cannot come from the reader, so it degrades to "does this file mention a mutation at all"
L43o="$TMP/sl43o"; : > "$L43o"
rc=0; GQL_LOG="$L43o" FAKE_EXEC_MODE=ok run_gql --engine store --query blockmut.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q -- '--query-file blockmut.graphql ' "$L43o" \
   && grep -q -- '--allow-mutations' "$L43o"; then ok
else bad G43o-block-string-mutation-optin "rc=$rc log=$(tr '\n' ';' < "$L43o")"; fi
# G43p: a top-level token the reader does not know IS a refusal while narrowing — the reason names
# the token instead of a bare "cannot parse"
L43p="$TMP/sl43p"; : > "$L43p"
rc=0; M="$TMP/m43p"; GQL_LOG="$L43p" CURL_MARKER="$M" FAKE_EXEC_MODE=ok \
  run_gql --engine store --query schema.graphql --operation FeSchema >"$O" 2>"$E" || rc=$?
assert G43p-unrecognized-token 3 "$rc" "$E" "unrecognized top-level token 'type'"
if ! grep -q 'store execute' "$L43p" && [ ! -f "$M" ]; then ok
else bad G43p-unrecognized-nothing-sent "log=$(tr '\n' ';' < "$L43p") curl=$([ -f "$M" ] && echo yes || echo no)"; fi
# G43q (bug): a UTF-8 BOM aborted the reader (multibyte conversion failure), and the swallowed
# stderr made that read as "0 operations" — a document that used to be sent became a refusal
L43q="$TMP/sl43q"; : > "$L43q"
rc=0; GQL_LOG="$L43q" FAKE_EXEC_MODE=ok run_gql --engine store --query bom.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q -- '--query-file bom.graphql ' "$L43q"; then ok
else bad G43q-bom-still-sent "rc=$rc log=$(tr '\n' ';' < "$L43q") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G43r (bug): every fragment in the document rode along, so the narrowed text carried one the
# operation never spreads — GraphQL rejects that outright, and a definitive GraphQL error is the
# one store-engine failure with no fallback left
QF43R="$TMP/qf43r.graphql"; rm -f "$QF43R"
rc=0; SHOPIFY_QF_SAVE="$QF43R" FAKE_EXEC_MODE=ok \
  run_gql --query multi.graphql --operation FeB >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^mutation FeB' "$QF43R" && ! grep -q 'fragment' "$QF43R"; then ok
else bad G43r-unused-fragment-dropped "rc=$rc qf=$(tr '\n' ';' < "$QF43R" 2>&1)"; fi

# G44: a definitive GraphQL error from `store execute` is an ANSWER, not an availability failure:
# the boxed {"errors":…} is unboxed onto stdout with exit 0 (the curl engine's HTTP-200 contract),
# the token engine is never tried — for a mutation that would risk executing it twice — and no
# store-skip verdict is recorded
QT44="$TMP/probe-gqlfail"; mkdir -p "$QT44"; L44="$TMP/sl44"; : > "$L44"
rc=0; M="$TMP/m44"; GQL_TMPDIR="$QT44" GQL_LOG="$L44" CURL_MARKER="$M" FAKE_EXEC_MODE=gqlfail \
  run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(jq -c '.errors[0].message' "$O" 2>/dev/null)" = '"Field x does not exist"' ] \
   && [ ! -f "$M" ] && [ "$(grep -c 'store execute' "$L44")" -eq 1 ] \
   && [ ! -f "$(gql_state "$QT44")/store-skip-test-store.myshopify.com" ]; then ok
else bad G44-gql-error-unboxed "rc=$rc out=$(head -c 120 "$O") err=$(head -c 160 "$E" | tr '\n' ' ') curl=$([ -f "$M" ] && echo yes || echo no)"; fi
rc=0; M="$TMP/m44m"; GQL_TMPDIR="$QT44" CURL_MARKER="$M" FAKE_EXEC_MODE=gqlfail \
  run_gql --query mutation.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"errors"' "$O" && [ ! -f "$M" ] && ! grep -q 'store_execute_failed_mutation' "$E"; then ok
else bad G44b-gql-error-mutation-no-fallback "rc=$rc out=$(head -c 120 "$O") err=$(head -c 160 "$E" | tr '\n' ' ') curl=$([ -f "$M" ] && echo yes || echo no)"; fi
# G44c: the phrase without parseable JSON behind it is an unrecognized failure — a query falls back
# (naming the unparseable box), a mutation stops with the double-execution warning (G1 shape),
# and neither writes a sticky mark (G40 shape)
rc=0; M="$TMP/m44n"; GQL_TMPDIR="$QT44" CURL_MARKER="$M" FAKE_EXEC_MODE=gqlfail-noisy \
  run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '"ok":true' "$O" && [ -f "$M" ] \
   && grep -q 'boxed error JSON could not be parsed' "$E"; then ok
else bad G44c-gql-error-noisy-query-falls-back "rc=$rc out=$(head -c 80 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
rc=0; M="$TMP/m44nm"; GQL_TMPDIR="$QT44" CURL_MARKER="$M" FAKE_EXEC_MODE=gqlfail-noisy \
  run_gql --query mutation.graphql >"$O" 2>"$E" || rc=$?
assert G44d-gql-error-noisy-mutation-stops 3 "$rc" "$E" "store_execute_failed_mutation"
if [ ! -f "$M" ] && [ ! -f "$(gql_state "$QT44")/store-skip-test-store.myshopify.com" ]; then ok
else bad G44d-no-fallback-no-mark "curl=$([ -f "$M" ] && echo yes || echo no) mark=$([ -f "$(gql_state "$QT44")/store-skip-test-store.myshopify.com" ] && echo yes || echo no)"; fi

# G45 (pin): today's `store execute --json` prints BARE data and the runner wraps it into the
# classic envelope
rc=0; FAKE_EXEC_MODE=ok run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(jq -c . "$O" 2>/dev/null)" = '{"data":{"ok":true}}' ]; then ok
else bad G45-bare-data-wrapped "rc=$rc out=$(head -c 120 "$O")"; fi
# G45b (bug): a CLI that starts printing the full envelope itself must not be wrapped twice —
# {"data":{"data":…}} is not an envelope any caller parses
rc=0; FAKE_EXEC_MODE=ok-envelope run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(jq -c . "$O" 2>/dev/null)" = '{"data":{"ok":true}}' ]; then ok
else bad G45b-envelope-not-double-wrapped "rc=$rc out=$(head -c 120 "$O")"; fi
# G45c: same for an {"errors":…} envelope — it passes through, so callers still gate on .errors
rc=0; FAKE_EXEC_MODE=ok-errors run_gql --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(jq -c '.errors[0].message' "$O" 2>/dev/null)" = '"Field x does not exist"' ] \
   && ! grep -q '"data"' "$O"; then ok
else bad G45c-errors-envelope-passthrough "rc=$rc out=$(head -c 120 "$O")"; fi

# G46 (bug): curl carried no timeouts, so a stalled Admin API call hung the caller — and every
# skill waiting on it — forever
A46="$TMP/curl-argv46"; : > "$A46"
rc=0; M="$TMP/m46"; CURL_MARKER="$M" CURL_ARGV="$A46" \
  run_gql --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q -- '--connect-timeout 20' "$A46" && grep -q -- '--max-time 120' "$A46"; then ok
else bad G46-curl-timeouts "rc=$rc argv=$(tr '\n' ';' < "$A46")"; fi

# G46b: the timeout itself is a transport failure — no half-response reaches stdout as data,
# and a QUERY carries no double-execution warning
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
assert G46b-curl-timeout-rc 5 "$rc" "$E" "error=curl_transport_failed"
if [ ! -s "$O" ] && ! grep -q 'hint=' "$E"; then ok
else bad G46c-query-no-mutation-hint "out=$(head -c 80 "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# G46d: a MUTATION that times out mid-flight may already have committed server-side — the caller
# gets the same "verify before re-running" warning the store engine gives (G1)
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query mutation.graphql >"$O" 2>"$E" || rc=$?
assert G46d-mutation-timeout-rc 5 "$rc" "$E" "error=curl_transport_failed"
if grep -q 'hint=the mutation may already have been applied' "$E"; then ok
else bad G46e-mutation-timeout-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G46f (bug): the hazard was read off the WHOLE document, so a timed-out QUERY selected out of a
# mixed document claimed a mutation may have landed. Under --operation only the named block counts.
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query multi.graphql --operation FeA >"$O" 2>"$E" || rc=$?
assert G46f-selected-query-timeout-rc 5 "$rc" "$E" "error=curl_transport_failed"
if ! grep -q 'hint=' "$E"; then ok
else bad G46f-selected-query-no-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G46h: a failure that never put the request on the wire (DNS, connect refused, TLS) leaves nothing
# to have been applied — no hint, even for a mutation
rc=0; FAKE_CURL_RC=7 run_gql --engine token --query mutation.graphql >"$O" 2>"$E" || rc=$?
assert G46h-connect-failure-rc 5 "$rc" "$E" "error=curl_transport_failed"
if ! grep -q 'hint=' "$E"; then ok
else bad G46h-connect-failure-no-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G46g: the mutation block from that same document still warns
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query multi.graphql --operation FeB >"$O" 2>"$E" || rc=$?
if grep -q 'hint=the mutation may already have been applied' "$E"; then ok
else bad G46g-selected-mutation-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G46i (bug): the hazard read was anchored to the start of a line, so a mutation declared mid-line
# timed out silently — the caller was never told the write may have landed
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query onelinemix.graphql --operation FeMM >"$O" 2>"$E" || rc=$?
if grep -q 'hint=the mutation may already have been applied' "$E"; then ok
else bad G46i-inline-mutation-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G46j: the query sharing that line stays quiet — the reader picks the named declaration, it does
# not just scan the file for the word
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query onelinemix.graphql --operation FeML >"$O" 2>"$E" || rc=$?
if ! grep -q 'hint=' "$E"; then ok
else bad G46j-inline-query-no-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G46k: on a document the reader refuses there is no declaration to consult, so the warning
# degrades to "does this file mention a mutation at all" — over-warning, never under-warning
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query blockmut.graphql >"$O" 2>"$E" || rc=$?
if grep -q 'hint=the mutation may already have been applied' "$E"; then ok
else bad G46k-unreadable-mutation-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# G46l: and the degrade still says nothing about a document that holds no mutation at all
rc=0; FAKE_CURL_RC=28 run_gql --engine token --query block.graphql >"$O" 2>"$E" || rc=$?
if ! grep -q 'hint=' "$E"; then ok
else bad G46l-unreadable-query-no-hint "err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# G47: --api-version is the per-call way to a non-default Admin API version (SHOPIFY_ADMIN_API_VERSION
# is the ambient one), and each engine spells it somewhere else — the URL path for curl, `--version` on the CLI argv
A47="$TMP/curl-argv47"; : > "$A47"
rc=0; CURL_ARGV="$A47" run_gql --engine token --api-version 2099-01 --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '/admin/api/2099-01/graphql.json' "$A47"; then ok
else bad G47-token-api-version "rc=$rc argv=$(tr '\n' ';' < "$A47")"; fi
L47="$TMP/sl47"; : > "$L47"
rc=0; GQL_LOG="$L47" FAKE_EXEC_MODE=ok \
  run_gql --engine store --api-version 2099-01 --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q -- '--version 2099-01' "$L47"; then ok
else bad G47b-store-api-version "rc=$rc calls=$(tr '\n' ';' < "$L47")"; fi
# G47c: with neither the flag nor SHOPIFY_ADMIN_API_VERSION the request still names a version —
# an empty segment there is a 404 on every call
A47C="$TMP/curl-argv47c"; : > "$A47C"
DEFV="$(sed -n 's/^API_VERSION="${SHOPIFY_ADMIN_API_VERSION:-\(.*\)}"$/\1/p' "$GQL")"
rc=0; CURL_ARGV="$A47C" run_gql --engine token --query query.graphql >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ -n "$DEFV" ] && grep -q "/admin/api/$DEFV/graphql.json" "$A47C"; then ok
else bad G47c-default-api-version "rc=$rc default=$DEFV argv=$(tr '\n' ';' < "$A47C")"; fi

# G49 (bug): `--help` used to be error=unknown_arg. It answers the call shape before the shared lib,
# the store resolution and the token read — no config, no credential, nothing on the wire — and it
# prints the header's own `# Usage:` block: two hand-maintained copies of a call shape are two
# copies free to disagree, and the header is the one a reader lands on.
GQLH="$TMP/gql-usage-header"
awk '/^# Usage:/ { f = 1 } f { if ($0 == "#" || $0 !~ /^#( |$)/) exit; sub(/^# ?/, ""); print }' \
  "$GQL" > "$GQLH"
for ha in --help -h; do
  rc=0; L49="$TMP/sl49"; : > "$L49"
  GQL_LOG="$L49" gql_run_at "$GQLDIR" "$ha" >"$O" 2>"$E" || rc=$?
  if [ "$rc" -eq 0 ] && [ ! -s "$E" ] && [ ! -s "$L49" ] \
     && [ "$(wc -l < "$GQLH" | tr -d ' ')" -eq 5 ] && sed '$d' "$O" | diff -q - "$GQLH" >/dev/null; then ok
  else bad "G49-help[$ha]" "rc=$rc diff=$(sed '$d' "$O" | diff - "$GQLH" | head -c 300 | tr '\n' ';') err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
done
# G49b: the pointer line that follows it names where the full contract lives
if [ "$(tail -1 "$O")" = "Full contract: the header of $GQL" ]; then ok
else bad G49b-help-pointer "tail=$(tail -1 "$O")"; fi
# G49c: --help among a real call's args is still a usage question — nothing is sent
rc=0; L49C="$TMP/sl49c"; : > "$L49C"; A49C="$TMP/curl-argv49c"; : > "$A49C"
CURL_ARGV="$A49C" GQL_LOG="$L49C" gql_run_at "$GQLDIR" --store test-store --query query.graphql --help \
  >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^Usage:' "$O" && [ ! -s "$L49C" ] && [ ! -s "$A49C" ]; then ok
else bad G49c-help-mid-args "rc=$rc argv=$(tr '\n' ';' < "$A49C") log=$(tr '\n' ';' < "$L49C")"; fi
# G49d: …and the refusal a guessed flag gets names the way out in one step
rc=0; gql_run_at "$GQLDIR" --bogus >"$O" 2>"$E" || rc=$?
assert G49d-unknown-arg-trailer 2 "$rc" "$E" "error=unknown_arg arg=--bogus (--help prints usage)"
# G49e (drift guard): the usage block spells every flag the parse loop accepts — an arm added
# without a block update leaves --help lying about the accepted set. The floor fails an extraction
# that silently matched nothing.
GQLF="$(awk '/^while \[ \$# -gt 0 \]; do/ { f = 1 } f && /^done$/ { exit } f && match($0, /^ *--[a-z-]+\)/) { s = substr($0, RSTART, RLENGTH); sub(/^ */, "", s); sub(/\)$/, "", s); print s }' "$GQL" | sort -u)"
missing=""; n=0
for fl in $GQLF; do n=$((n + 1)); grep -q -- "${fl}[^a-z-]" "$GQLH" || missing="$missing $fl"; done
if [ "$n" -ge 9 ] && [ -z "$missing" ]; then ok
else bad G49e-usage-lists-flags "n=$n missing=[$missing]"; fi
# G49f: the scan is positional, which the header states outright — a flag VALUE of `-h` reads as a
# usage question, and the request it rode in on is never sent
rc=0; L49F="$TMP/sl49f"; : > "$L49F"; A49F="$TMP/curl-argv49f"; : > "$A49F"
CURL_ARGV="$A49F" GQL_LOG="$L49F" gql_run_at "$GQLDIR" --store test-store --query query.graphql --operation -h \
  >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^Usage:' "$O" && [ ! -s "$A49F" ] && grep -q 'VALUE of `-h`' "$GQL"; then ok
else bad G49f-help-in-value-position "rc=$rc argv=$(tr '\n' ';' < "$A49F") out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# ---------------------------------------- create-preview-theme.sh cap classifier --
CAP_RE='theme limit|maximum number of themes|too many themes|may only have [0-9]+ themes'
if grep -qF "$CAP_RE" "$CPT"; then ok; else bad C1-pattern-in-script "cap regex in the test drifted from the script"; fi
if printf 'You have reached your theme limit.\n' | grep -qiE "$CAP_RE"; then ok; else bad C2-real-cap "true cap message not classified"; fi
if printf 'The maximum number of themes has been reached\n' | grep -qiE "$CAP_RE"; then ok; else bad C3-real-cap2 "true cap message not classified"; fi
# C3b: the wording the CLI actually prints — one boxed line, padded to the box width
if printf '│  A shop may only have 100 themes                                             │\n' \
   | grep -qiE "$CAP_RE"; then ok; else bad C3b-boxed-cap "boxed CLI cap message not classified"; fi
if printf 'Error pushing theme: rate limit exceeded, too many requests\n' | grep -qiE "$CAP_RE"; then
  bad C4-rate-limit-fp "rate-limit stderr still classified as theme cap"
else ok; fi

# -------------------------------------- create-preview-theme.sh against a stub CLI --
# The script is driven with a PATH shim for `shopify` that appends every argv line (and the
# Theme Access token it was handed) to $CPT_LOG, so "the push never ran" / "the orphan was
# deleted" are assertable, not inferred from the report.
# NB create-preview-theme.sh prints error= on STDOUT, not stderr — every case greps $O.
CPTD="$TMP/cpt"; mkdir -p "$CPTD/shim" "$CPTD/repo/assets" "$CPTD/repo/sections" "$CPTD/toml"
cp "$CPT" "$CPTD/cpt.sh"; cp "$COMMON" "$STL" "$CPTD/"
printf 'x{}\n' > "$CPTD/repo/assets/app.css"
# a real section schema, so the overlay read-back's unknown-type filter has a KNOWN type
# (main-product, by filename; text, by schema block) to tell apart from an alien one
printf '<div></div>\n{%% schema %%}\n{"name":"Product","blocks":[{"type":"text","name":"Text"}]}\n{%% endschema %%}\n' > "$CPTD/repo/sections/main-product.liquid"
cat > "$CPTD/repo/shopify.theme.toml" <<'EOF'
[environments.development]
store = "acme-dev"
theme = "111"
password = "shptka_fixture1234"
EOF
printf "[environments.development]\nstore = 'acme-dev'\ntheme = '111'\npassword = 'shptka_fixture1234'\n" > "$CPTD/toml/single.toml"
printf '[environments.development]\nstore = acme-dev   # legacy handle\ntheme = 111  # dev\npassword = "shptka_fixture1234"\n' > "$CPTD/toml/bare.toml"
printf "[environments.development]\nstore = 'acme-dev'\ntheme = 'theme = 111'\npassword = 'shptka_fixture1234'\n" > "$CPTD/toml/badid.toml"
printf "[environments.development]\nstore = 'acme dev'\ntheme = '111'\npassword = 'shptka_fixture1234'\n" > "$CPTD/toml/badstore.toml"

# fake shopify CLI. GOTCHA: never put brace-JSON inside ${VAR:-default} — the first `}` closes the
# expansion, which mangles the list JSON into an EMPTY theme name and looks exactly like a script bug.
cat > "$CPTD/shim/shopify" <<'FAKE'
#!/usr/bin/env bash
if [ -n "${CPT_LOG:-}" ]; then
  printf 'argv=%s\n' "$*" >> "$CPT_LOG"
  # `<unset>` tells an unexported token (the CLI-session run) apart from an exported empty one
  printf 'token=%s\n' "${SHOPIFY_CLI_THEME_TOKEN-<unset>}" >> "$CPT_LOG"
fi
# CPT_ARGV_LINES: every call's argv one <arg> per element, so a value that word-split shows up
[ -n "${CPT_ARGV_LINES:-}" ] && { printf '<%s>' "$@"; echo; } >> "$CPT_ARGV_LINES"
# FAKE_REJECT_STORE: every call at that store is the CLI's auth rejection — a token minted for another
# store; FAKE_REJECT_MSG replaces the rejection text (a CLI session that is not logged in, say)
if [ -n "${FAKE_REJECT_STORE:-}" ]; then
  prev=""; for a in "$@"; do
    [ "$prev" = "--store" ] && [ "$a" = "$FAKE_REJECT_STORE" ] \
      && { printf '%s\n' "${FAKE_REJECT_MSG:-│  Invalid API key or access token (unrecognized login or wrong password)  │}" >&2; exit 1; }
    prev="$a"
  done
fi
is_only=0; case "$*" in *"--only"*) is_only=1 ;; esac
# a push at an EXISTING theme reports that theme back; a new (--unpublished) one gets a fresh id
nid=""; prev=""; for a in "$@"; do
  if [ "$prev" = "--theme" ]; then case "$a" in ''|*[!0-9]*) ;; *) nid="$a" ;; esac; fi
  prev="$a"
done
[ -n "$nid" ] || nid="${FAKE_NEW_ID:-222}"
case "$1 ${2:-}" in
  "theme list")
    [ -n "${FAKE_LIST_FAIL:-}" ] && { echo "Error: could not reach the Admin API" >&2; exit 1; }
    # FAKE_LIST_COUNT (a counter file) + FAKE_LIST_AT_<n>: the n-th list call answers that value
    if [ -n "${FAKE_LIST_COUNT:-}" ]; then
      n=0; [ -f "$FAKE_LIST_COUNT" ] && n="$(cat "$FAKE_LIST_COUNT")"; n=$((n + 1)); echo "$n" > "$FAKE_LIST_COUNT"
      v="FAKE_LIST_AT_$n"; [ -n "${!v:-}" ] && { printf '%s\n' "${!v}"; exit 0; }
    fi
    # FAKE_LIST2 + FAKE_LIST_MARK: a list answers FAKE_LIST while the mark file is absent and
    # FAKE_LIST2 once it exists — how a test shows a theme "appearing" mid-run. The CODE push drops
    # the mark (`--unpublished` creates the theme server-side before uploading, so even a failed
    # push leaves one behind); a build script dropping it instead plays a CONCURRENT run.
    if [ -n "${FAKE_LIST2:-}" ] && [ -f "${FAKE_LIST_MARK:-/dev/null}" ]; then printf '%s\n' "$FAKE_LIST2"
    elif [ -n "${FAKE_LIST:-}" ]; then printf '%s\n' "$FAKE_LIST"
    else cat <<'J'
[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":555,"name":"[ABC-1] Kever","role":"unpublished"},{"id":999,"name":"Live Theme","role":"live"}]
J
    fi ;;
  "theme pull")
    # FAKE_PULL_STUBBORN = a CLI that traps SIGTERM (oclif does), so an unbounded `wait` in the
    # script's cleanup would hold the whole process for the rest of the pull
    [ -n "${FAKE_PULL_STUBBORN:-}" ] && trap '' TERM INT
    [ -n "${CPT_PULL_MARK:-}" ] && : > "$CPT_PULL_MARK"
    [ -n "${FAKE_PULL_SLEEP:-}" ] && sleep "$FAKE_PULL_SLEEP"
    [ -n "${CPT_PULL_DONE:-}" ] && : > "$CPT_PULL_DONE"
    [ -n "${FAKE_PULL_FAIL:-}" ] && { echo "Error: could not pull settings (503)" >&2; exit 1; }
    # FAKE_PULL_FAIL_NONDEV: only pulls off a NON-dev theme fail — the overlay read-back, while
    # the dev-theme settings pull stays healthy
    [ -n "${FAKE_PULL_FAIL_NONDEV:-}" ] && [ "$nid" != "111" ] && { echo "Error: could not pull (503)" >&2; exit 1; }
    p=""; prev=""; for a in "$@"; do [ "$prev" = "--path" ] && p="$a"; prev="$a"; done
    # FAKE_PULL_EMPTY: the pull exits 0 having written NOTHING — an id with no customizer content
    [ -n "${FAKE_PULL_EMPTY:-}" ] && { mkdir -p "$p"; exit 0; }
    mkdir -p "$p/config"; printf '{"current":{"pulled":1}}\n' > "$p/config/settings_data.json"
    # FAKE_PULL_TPL: the theme also carries a product template referencing a block type.
    # FAKE_PULL_BANNER prefixes it with the auto-generated /*…*/ header Shopify stamps onto every
    # theme *.json it serves — the real input shape, which plain jq refuses to parse.
    if [ -n "${FAKE_PULL_TPL:-}" ]; then
      mkdir -p "$p/templates"
      : > "$p/templates/product.json"
      [ -n "${FAKE_PULL_BANNER:-}" ] && printf '/*\n * Auto-generated by Shopify.\n */\n' >> "$p/templates/product.json"
      # settings.type is a CONTENT value, not a schema reference: only a structural read excludes
      # it, so its absence from unknown_types= is what tells the jq path apart from the raw scan
      printf '{"sections":{"main":{"type":"main-product","settings":{"type":"delivery_promo"},"blocks":{"b1":{"type":"delivery_banner"}},"block_order":["b1"]}},"order":["main"]}\n' >> "$p/templates/product.json"
    fi
    # FAKE_VERIFY_DROP: a pull off any NON-dev theme (the overlay read-back) omits these files —
    # Shopify's silent server-side rejection. FAKE_VERIFY_DROP_ONCE names a mark file: the drop
    # happens only while the mark is absent (consistency lag, not a rejection).
    if [ "$nid" != "111" ] && [ -n "${FAKE_VERIFY_DROP:-}" ]; then
      if [ -z "${FAKE_VERIFY_DROP_ONCE:-}" ] || [ ! -f "$FAKE_VERIFY_DROP_ONCE" ]; then
        [ -n "${FAKE_VERIFY_DROP_ONCE:-}" ] && : > "$FAKE_VERIFY_DROP_ONCE"
        for f in $FAKE_VERIFY_DROP; do rm -f "$p/$f"; done
      fi
    fi ;;
  "theme push")
    [ "$is_only" -eq 0 ] && [ -n "${FAKE_LIST_MARK:-}" ] && : > "$FAKE_LIST_MARK"
    # FAKE_PUSH_THROTTLE_N throttles the first N CODE pushes (429-style stderr) then succeeds —
    # the retry loop's counterpart; FAKE_PUSH_COUNT is its cross-invocation counter file.
    if [ "$is_only" -eq 0 ] && [ -n "${FAKE_PUSH_THROTTLE_N:-}" ]; then
      n=0; [ -f "${FAKE_PUSH_COUNT:?}" ] && n="$(cat "$FAKE_PUSH_COUNT")"
      if [ "$n" -lt "$FAKE_PUSH_THROTTLE_N" ]; then
        echo $((n + 1)) > "$FAKE_PUSH_COUNT"
        printf '│  Throttled\n' >&2; exit 1
      fi
    fi
    [ "$is_only" -eq 1 ] && [ -n "${FAKE_PUSH_ONLY_FAIL:-}" ] && { printf '%s\n' "$FAKE_PUSH_ONLY_FAIL" >&2; exit 1; }
    # FAKE_PUSH_CODE_STDOUT: what the failing CODE push also answers on stdout (--json)
    [ "$is_only" -eq 0 ] && [ -n "${FAKE_PUSH_CODE_FAIL:-}" ] && {
      [ -z "${FAKE_PUSH_CODE_STDOUT:-}" ] || printf '%s\n' "$FAKE_PUSH_CODE_STDOUT"
      printf '%s\n' "$FAKE_PUSH_CODE_FAIL" >&2; exit 1; }
    # CPT_PUSH_PATH_SAVE keeps a copy of the assembled code dir a CODE push received — the script
    # deletes that temp dir on exit, so what it contained is only observable from inside the push
    if [ "$is_only" -eq 0 ] && [ -n "${CPT_PUSH_PATH_SAVE:-}" ]; then
      p=""; prev=""; for a in "$@"; do [ "$prev" = "--path" ] && p="$a"; prev="$a"; done
      [ -n "$p" ] && cp -R "$p" "$CPT_PUSH_PATH_SAVE"
    fi
    # FAKE_PUSH_JSON: the whole --json answer, verbatim — for a payload the default printf cannot
    # express (a gid-shaped theme id above all). Same gotcha: the value is never a ${…:-default}.
    [ "$is_only" -eq 0 ] && [ -n "${FAKE_PUSH_JSON:-}" ] && { printf '%s\n' "$FAKE_PUSH_JSON"; exit 0; }
    printf '{"theme":{"id":%s,"preview_url":"https://acme-dev.myshopify.com/?preview_theme_id=%s","editor_url":"https://admin.shopify.com/store/acme-dev/themes/%s/editor"}}\n' "$nid" "$nid" "$nid" ;;
  "theme duplicate")
    [ -n "${FAKE_DUP_FAIL:-}" ] && { printf '%s\n' "$FAKE_DUP_FAIL" >&2; exit 1; }
    [ -n "${FAKE_DUP_STDERR:-}" ] && printf '%s\n' "$FAKE_DUP_STDERR" >&2
    [ -n "${FAKE_DUP_EMPTY:-}" ] && exit 0
    [ -n "${FAKE_DUP_JSON:-}" ] && { printf '%s\n' "$FAKE_DUP_JSON"; exit 0; }
    printf '{"theme":{"id":%s,"name":"copy","role":"unpublished"}}\n' "${FAKE_DUP_ID:-333}" ;;
  "theme delete") [ -n "${FAKE_DELETE_FAIL:-}" ] && exit 1; exit 0 ;;
  "version") echo "4.5.2" ;;
  *) echo "shim: unhandled: $*" >&2; exit 1 ;;
esac
exit 0
FAKE
# a build that only succeeds while the settings pull is already in flight (F3 concurrency probe)
cat > "$CPTD/waitpull.sh" <<'W'
#!/usr/bin/env bash
i=0
while [ "$i" -lt 60 ]; do
  [ -f "${CPT_PULL_MARK:-/dev/null}" ] && exit 0
  sleep 0.1; i=$((i + 1))
done
echo "the settings pull had not started by the end of the build" >&2; exit 1
W
# the same probe, one step stricter: the pull must still be RUNNING when the build ends, which is
# the overlap F3 exists to create — waiting for the start mark alone cannot tell a concurrent pull
# from one that ran to completion before the build began
cat > "$CPTD/overlap.sh" <<'W'
#!/usr/bin/env bash
i=0
while [ "$i" -lt 60 ]; do
  [ -f "${CPT_PULL_MARK:-/dev/null}" ] && break
  sleep 0.1; i=$((i + 1))
done
[ -f "${CPT_PULL_MARK:-/dev/null}" ] || { echo "the settings pull never started" >&2; exit 1; }
[ -f "${CPT_PULL_DONE:-/dev/null}" ] && { echo "the settings pull had already finished" >&2; exit 1; }
exit 0
W
# plays a CONCURRENT run: the listing changes (FAKE_LIST → FAKE_LIST2) while THIS run is building
cat > "$CPTD/dropmark.sh" <<'W'
#!/usr/bin/env bash
: > "${FAKE_LIST_MARK:?}"
exit 0
W
# records the BRAND the build saw
cat > "$CPTD/brand.sh" <<'W'
#!/usr/bin/env bash
printf '%s' "${BRAND-<unset>}" > "${CPT_BRAND_OUT:-/dev/null}"
exit 0
W
# records that it ran, so a case can assert a refusal landed BEFORE the build
cat > "$CPTD/markbuild.sh" <<'W'
#!/usr/bin/env bash
: > "${CPT_BUILD_MARK:-/dev/null}"
exit 0
W
# fake npm: `npm run <name>` resolves scripts.<name> out of ./package.json and runs it with sh,
# the way real npm does. Every invocation is appended to $CPT_LOG as `npm=…`, so "the default
# build ran" / "nothing was executed" are assertable rather than inferred.
cat > "$CPTD/shim/npm" <<'NPM'
#!/usr/bin/env bash
[ -n "${CPT_LOG:-}" ] && printf 'npm=%s\n' "$*" >> "$CPT_LOG"
[ "${1:-}" = "run" ] || { echo "npm shim: unhandled: $*" >&2; exit 1; }
cmd="$(node -e 'const fs=require("fs");const p=JSON.parse(fs.readFileSync("package.json","utf8"));const s=(p.scripts||{})[process.argv[1]];if(typeof s!=="string")process.exit(1);process.stdout.write(s)' "${2:-}")" \
  || { echo "npm ERR! Missing script: \"${2:-}\"" >&2; exit 1; }
sh -c "$cmd"
NPM
# The build targets the cases pass to --build-script; `build` is the one the script runs when no
# flag is passed at all.
cat > "$CPTD/repo/package.json" <<EOF
{
  "name": "cpt-fixture",
  "private": true,
  "scripts": {
    "build": "$CPTD/markbuild.sh",
    "markbuild": "$CPTD/markbuild.sh",
    "brandbuild": "$CPTD/brand.sh",
    "dropmark": "$CPTD/dropmark.sh",
    "waitpull": "$CPTD/waitpull.sh",
    "overlap": "$CPTD/overlap.sh",
    "failbuild": "exit 1"
  }
}
EOF
chmod +x "$CPTD/brand.sh" "$CPTD/shim/shopify" "$CPTD/shim/npm" "$CPTD/waitpull.sh" "$CPTD/overlap.sh" "$CPTD/markbuild.sh" "$CPTD/dropmark.sh"

run_cpt_at() { # run_cpt_at <cwd> <path-prefix> <log-file> <env=val…> -- <args…>
  local dir="$1" pfx="$2" log="$3"; shift 3
  local envs=(); while [ "$1" != "--" ]; do envs+=("$1"); shift; done; shift
  (cd "$dir" && PATH="$pfx" CPT_LOG="$log" env "${envs[@]}" \
     "$BASH_BIN" "$CPTD/cpt.sh" "$@") >"$O" 2>"$E"
}
# the same run pinned to the fixture repo and its shim PATH — what nearly every case below wants
run_cpt() { # run_cpt <log-file> <env=val…> -- <args…>   ; stdout -> $O, stderr -> $E
  run_cpt_at "$CPTD/repo" "$CPTD/shim:$PATH" "$@"
}
cpt_calls() { grep -c "argv=$1" "$2" 2>/dev/null || true; }

# P0: the script sources _shopify-common.sh from its own dir — a copy without it stops with the
# stdout error= contract (exit 1) before the CLI is touched, so the fixture copy above is load-bearing
LONE_CPT="$TMP/lonecpt"; mkdir -p "$LONE_CPT"; cp "$CPT" "$LONE_CPT/cpt.sh"
rc=0; L="$TMP/cpt0"; : > "$L"
(cd "$CPTD/repo" && PATH="$CPTD/shim:$PATH" CPT_LOG="$L" "$BASH_BIN" "$LONE_CPT/cpt.sh" info) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 1 ] && grep -q "^error=common_lib_not_found path=$LONE_CPT/_shopify-common.sh$" "$O" && [ ! -s "$L" ]; then ok
else bad P0-common-lib-missing "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# P0b: same contract for the pin library — the _shopify-common.sh copy is load-bearing here,
# without it P0's guard answers first and this case proves nothing
LONE_ST="$TMP/lonecpt-st"; mkdir -p "$LONE_ST"; cp "$CPT" "$LONE_ST/cpt.sh"; cp "$COMMON" "$LONE_ST/"
rc=0; L="$TMP/cpt0b"; : > "$L"
(cd "$CPTD/repo" && PATH="$CPTD/shim:$PATH" CPT_LOG="$L" "$BASH_BIN" "$LONE_ST/cpt.sh" info) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 1 ] && grep -q "^error=session_lib_not_found path=$LONE_ST/session-theme.sh$" "$O" && [ ! -s "$L" ]; then ok
else bad P0b-session-lib-missing "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# P1 (bug): `refresh --theme <live id>` must be refused BEFORE any push — a mistyped id
# otherwise ships branch code onto the storefront
rc=0; L="$TMP/cpt1"; : > "$L"; run_cpt "$L" NO=1 -- refresh --theme 999 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=live_theme_write_refused' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P1-refresh-live-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P1b (bug): the same guard on the name path — `create --reuse` whose name collides with the
# live theme overlays the storefront with the dev theme's settings
rc=0; L="$TMP/cpt1b"; : > "$L"; run_cpt "$L" NO=1 -- create --name "Live Theme" --reuse --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=live_theme_write_refused' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P1b-reuse-live-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P1c (pin): a non-live reuse target still goes through
rc=0; L="$TMP/cpt1c"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":555,"name":"PREVIEW-X","role":"unpublished"}]' \
  -- create --name "PREVIEW-X" --reuse --no-build || rc=$?
# the name lookup, the ambiguity count and the role guard share ONE `theme list` call
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && grep -q '^reused=true$' "$O" \
   && [ "$(cpt_calls 'theme list' "$L")" -eq 1 ]; then ok
else bad P1c-reuse-allowed "rc=$rc out=$(tr '\n' ';' < "$O") lists=$(cpt_calls 'theme list' "$L")"; fi

# P2 (bug): single-quoted TOML values used to yield the WHOLE LINE — `--store "store = 'acme-dev'"`
# reached the CLI and `info` still exited 0, which the skill reads as success
rc=0; L="$TMP/cpt2"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/single.toml" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-dev$' "$O" && grep -q '^dev_theme_id=111$' "$O" \
   && grep -q '^dev_theme_name=\[DEV\] Kever$' "$O" \
   && grep -q 'argv=theme list --store acme-dev --json' "$L"; then ok
else bad P2-toml-single-quoted "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P2b: the same shape for password= used to export the whole line as the Theme Access token,
# which also skipped the shp*_ fallback (fixture token, never a real secret)
if grep -q '^token=shptka_fixture1234$' "$L"; then ok
else bad P2b-toml-single-quoted-token "log=$(tr '\n' ';' < "$L")"; fi

# P62 (bug): run from inside a task workspace, the config was `not found` — the toml is now the
# nearest one up to the checkout root; everything else stays cwd-relative, so a write mode from
# there is still refused as the wrong directory before anything is built or pushed
P62="$TMP/cpt62"; mkdir -p "$P62/.claude/tasks/ABC-1/tmp" "$P62/assets"; git -C "$P62" init -q 2>/dev/null
cp "$CPTD/repo/shopify.theme.toml" "$P62/"
rc=0; L="$TMP/cpt62l"; : > "$L"
run_cpt_at "$P62/.claude/tasks/ABC-1/tmp" "$CPTD/shim:$PATH" "$L" NO=1 -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-dev$' "$O" && grep -q '^dev_theme_id=111$' "$O"; then ok
else bad P62-toml-from-task-subdir "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt62b"; : > "$L"
run_cpt_at "$P62/.claude/tasks/ABC-1/tmp" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=not_a_theme_checkout' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P62b-subdir-write-still-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi
# P62c: outside a checkout the lookup is the cwd's alone, message unchanged
rc=0; L="$TMP/cpt62c"; : > "$L"; mkdir -p "$TMP/cpt62-nogit/sub"; cp "$CPTD/repo/shopify.theme.toml" "$TMP/cpt62-nogit/"
run_cpt_at "$TMP/cpt62-nogit/sub" "$CPTD/shim:$PATH" "$L" NO=1 -- info || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=config not found: shopify.theme.toml (run from the project root, or set TOML_PATH)$' "$O"; then ok
else bad P62c-no-git-unchanged "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi
# P62d/P62e: from the physical `.claude/tasks/<id>` of a checkout with linked worktrees the walk
# picks nothing, so `pin` / `--pin-toml` can never rewrite a toml that may be the other checkout's
P62W="$TMP/cpt62w"; mkdir -p "$P62W/.claude/tasks/ABC-1" "$P62W/assets"; git -C "$P62W" init -q 2>/dev/null
mkdir -p "$P62W/.git/worktrees/wt"; cp "$CPTD/repo/shopify.theme.toml" "$P62W/"
P62H="$(cksum < "$P62W/shopify.theme.toml")"; P62C="$(cd "$P62W/.claude/tasks/ABC-1" && pwd -P)"
for P62A in "pin --theme 222" "create --name X --no-build --pin-toml"; do
  rc=0; L="$TMP/cpt62d"; : > "$L"
  # shellcheck disable=SC2086
  run_cpt_at "$P62C" "$CPTD/shim:$PATH" "$L" FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":222,"name":"[ABC-1] session","role":"unpublished"},{"id":999,"name":"Live Theme","role":"live"}]' -- $P62A || rc=$?
  if [ "$rc" -ne 0 ] && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ] && grep -q '^note=toml_walk_skipped dir=' "$E" \
     && [ "$(cksum < "$P62W/shopify.theme.toml")" = "$P62H" ]; then ok
  else bad "P62d-linked-worktrees-no-write ($P62A)" "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') err=$(head -c 160 "$E" | tr '\n' ' ')"; fi
done

# P2c: bare values with a trailing comment
rc=0; L="$TMP/cpt2c"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/bare.toml" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-dev$' "$O" && grep -q '^dev_theme_id=111$' "$O"; then ok
else bad P2c-toml-bare "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P3 (bug): a dev theme id that is not digits is a mis-parse or a typo — it must fail loudly
# instead of becoming `--theme "theme = 111"` on a pull that then orphans the pushed theme
rc=0; L="$TMP/cpt3"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/badid.toml" -- info || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=invalid_dev_theme_id' "$O" && [ ! -s "$L" ]; then ok
else bad P3-bad-theme-id "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P3b: a store value that cannot be a shop handle is refused before any CLI call
rc=0; L="$TMP/cpt3b"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/badstore.toml" -- info || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=invalid_store' "$O" && [ ! -s "$L" ]; then ok
else bad P3b-bad-store "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P4 (bug): a failed settings PULL used to orphan the just-created theme — no delete, and not
# even a created_theme= line, so the caller could not name the theme burning a slot
rc=0; L="$TMP/cpt4"; : > "$L"
run_cpt "$L" FAKE_PULL_FAIL=1 -- create --name "PREVIEW-A" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=overlay_pull_failed' "$O" \
   && grep -q '^created_theme=222$' "$O" && grep -q '^created_theme_deleted=yes$' "$O" \
   && grep -q 'argv=theme delete --store acme-dev --theme 222 --force' "$L"; then ok
else bad P4-pull-fail-cleanup "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P5 (bug): a transient/auth overlay-push failure is NOT settings drift — the drift verdict sends
# the developer to manual duplication, so it must be gated on the drift wording
rc=0; L="$TMP/cpt5"; : > "$L"
run_cpt "$L" FAKE_PUSH_ONLY_FAIL='Error: Request failed with status code 503 (Service Unavailable)' \
  -- create --name "PREVIEW-B" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=overlay_push_failed' "$O" && ! grep -q 'settings_drift' "$O" \
   && grep -q '503' "$O" && grep -q '^created_theme_deleted=yes$' "$O"; then ok
else bad P5-overlay-push-failed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P5b (bug): an auth rejection contains the word "invalid" — it used to match the drift pattern
# directly, which is the highest-confidence wrong verdict of the three
rc=0; L="$TMP/cpt5b"; : > "$L"
run_cpt "$L" FAKE_PUSH_ONLY_FAIL='ERROR: [API] Invalid API key or access token' \
  -- create --name "PREVIEW-C" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=overlay_push_failed' "$O" && ! grep -q 'settings_drift' "$O"; then ok
else bad P5b-auth-not-drift "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P5c (pin): a REAL drift message still reports settings_drift + the manual-duplication path
rc=0; L="$TMP/cpt5c"; : > "$L"
run_cpt "$L" FAKE_PUSH_ONLY_FAIL='sections.custom-hero: Invalid value for "type"; blocks must be defined' \
  -- create --name "PREVIEW-D" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=settings_drift' "$O" && grep -q '^created_theme_deleted=yes$' "$O"; then ok
else bad P5c-real-drift-kept "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P5d (bug): with --reuse nothing is deleted, so the theme is left with this branch's code and
# half-applied settings — that mixed state must be stated, not left for the developer to discover.
# The theme pre-existed this run, so it is reported as `theme=`: `created_theme=` +
# `created_theme_deleted=no` reads as "an orphan I created is still on the store, clean it up".
rc=0; L="$TMP/cpt5d"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":555,"name":"PREVIEW-X","role":"unpublished"}]' FAKE_PUSH_ONLY_FAIL='Error: socket hang up' \
  -- create --name "PREVIEW-X" --reuse --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=overlay_push_failed' "$O" && grep -q '^theme=555$' "$O" \
   && ! grep -q '^created_theme' "$O" \
   && grep -q '^reused=true$' "$O" && grep -q '^mixed_state=' "$O" \
   && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad P5d-reuse-mixed-state "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P6 (bug): Shopify allows duplicate theme names — `--reuse` used to pick whichever came first in
# the API's list order, so the target silently flipped between runs
rc=0; L="$TMP/cpt6"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":301,"name":"PREVIEW-DUP","role":"unpublished"},{"id":302,"name":"PREVIEW-DUP","role":"unpublished"}]' \
  -- create --name "PREVIEW-DUP" --reuse --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=ambiguous_name' "$O" && grep -q -- '--theme' "$O" \
   && grep -q '301' "$O" && grep -q '302' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P6-ambiguous-name "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P7 (F3): the settings pull runs CONCURRENTLY with the build — the build command here only
# succeeds once the pull has started, so a serial script fails this case
rc=0; L="$TMP/cpt7"; : > "$L"; PM="$TMP/cpt7.pull"; rm -f "$PM"
run_cpt "$L" CPT_PULL_MARK="$PM" -- create --name "PREVIEW-E" --build-script waitpull || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^built=yes$' "$O" \
   && grep -q '^preview_url=https://' "$O" && [ -f "$PM" ]; then ok
else bad P7-pull-concurrent-with-build "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 160 "$E" | tr '\n' ' ')"; fi

# P7b (F3): a backgrounded pull that FAILS must never become a silent success, even when the
# build outlives it (the `wait` status is the only evidence left by then)
rc=0; L="$TMP/cpt7b"; : > "$L"; PM="$TMP/cpt7b.pull"; rm -f "$PM"
run_cpt "$L" CPT_PULL_MARK="$PM" FAKE_PULL_FAIL=1 -- create --name "PREVIEW-F" --build-script waitpull || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=overlay_pull_failed' "$O" && grep -q '^created_theme_deleted=yes$' "$O"; then ok
else bad P7b-background-pull-failure-propagates "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P7c (F3 pin): error PRECEDENCE is caller-visible — a code-push failure still reports
# push_code_failed even though the settings pull already failed in the background
rc=0; L="$TMP/cpt7c"; : > "$L"
run_cpt "$L" FAKE_PULL_FAIL=1 FAKE_PUSH_CODE_FAIL='Error: asset rejected' \
  -- create --name "PREVIEW-G" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=push_code_failed' "$O" && ! grep -q 'overlay_pull_failed' "$O" \
   && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad P7c-error-precedence "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P8 (pin): the happy path — code push ignores settings, the overlay pushes settings only
# (temp-dir cleanup is P14/P14b's job)
rc=0; L="$TMP/cpt8"; : > "$L"
run_cpt "$L" NO=1 -- create --name "PREVIEW-H" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^reused=false$' "$O" \
   && grep -q '^built=skipped$' "$O" \
   && grep -q 'argv=theme push --store acme-dev --unpublished --theme PREVIEW-H .*--ignore config/settings_data.json' "$L" \
   && grep -q 'argv=theme push --store acme-dev --theme 222 .*--only config/settings_data.json' "$L" \
   && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad P8-happy-path "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P9 (pin): the theme-cap classifier still short-circuits before push_code_failed
rc=0; L="$TMP/cpt9"; : > "$L"
run_cpt "$L" FAKE_PUSH_CODE_FAIL='You have reached your theme limit.' \
  -- create --name "PREVIEW-I" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=theme_limit' "$O" && ! grep -q 'push_code_failed' "$O"; then ok
else bad P9-theme-limit "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P9b (bug): the stderr the CLI really prints when the store is at the cap — a boxed sentence.
# Read as push_code_failed it sends the caller hunting a rejected asset that does not exist.
rc=0; L="$TMP/cpt9b"; : > "$L"
run_cpt "$L" FAKE_PUSH_CODE_FAIL='╭─ error ──────────────────────────────────────────────────────────────────────╮
│                                                                              │
│  A shop may only have 100 themes                                             │
╰──────────────────────────────────────────────────────────────────────────────╯' \
  -- create --name "PREVIEW-I2" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=theme_limit' "$O" && ! grep -q 'push_code_failed' "$O"; then ok
else bad P9b-theme-limit-boxed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P9c (bug): a failed push whose stderr holds only the host's claude-code-hint tag — the cause the
# CLI gave on stdout is quoted as cli_answer=, the tag is not the tail, and the run exits 1
HINT_TAG='<claude-code-hint v="1" type="plugin" value="shopify-ai-toolkit@claude-plugins-official" />'
rc=0; L="$TMP/cpt9c"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="" FAKE_PUSH_CODE_FAIL="$HINT_TAG" FAKE_PUSH_CODE_STDOUT='{"message":"Upload refused","errors":["x"]}' \
  -- create --name "PREVIEW-I3" --reuse --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -qx 'error=push_code_failed' "$O" \
   && grep -qx 'cli_answer={"message":"Upload refused","errors":\["x"\]}' "$O" \
   && grep -qx '(no error text on stderr)' "$O" && ! grep -q 'claude-code-hint' "$O"; then ok
else bad P9c-push-fail-cli-answer "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# P9d (bug): the same silent failure on a store whose pre-push listing holds 100 themes is the cap
CAP_LIST="$(jq -cn '[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"}] + [range(1;99) | {id:(5000+.),name:"old \(.)",role:"unpublished"}]')"
rc=0; L="$TMP/cpt9d"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="" FAKE_LIST="$CAP_LIST" FAKE_PUSH_CODE_FAIL="$HINT_TAG" \
  -- create --name "PREVIEW-I4" --reuse --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=theme_limit count=100 store=acme-dev — the push failed with no cause from the CLI' "$O" \
   && grep -qx 'cli_answer=empty' "$O" && ! grep -q 'push_code_failed' "$O" && ! grep -q 'claude-code-hint' "$O" \
   && grep -q '^error=theme_limit .*delete an old theme and re-run$' "$O" && ! grep -q 'with --reuse' "$O"; then ok
else bad P9d-push-fail-theme-count "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# P9d1: a plain create (no --reuse) at the same count is offered --reuse as the other remedy
rc=0; L="$TMP/cpt9d1"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="" FAKE_LIST="$CAP_LIST" FAKE_PUSH_CODE_FAIL="$HINT_TAG" \
  -- create --name "PREVIEW-I4" --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=theme_limit count=100 .*delete an old theme and re-run, or re-run with --reuse$' "$O"; then ok
else bad P9d1-theme-count-offers-reuse "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# P9d2: at the same count a failure the CLI DID explain stays push_code_failed
rc=0; L="$TMP/cpt9d2"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="" FAKE_LIST="$CAP_LIST" FAKE_PUSH_CODE_FAIL='Error: asset rejected' \
  -- create --name "PREVIEW-I4" --reuse --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -qx 'error=push_code_failed' "$O" && ! grep -q 'theme_limit' "$O" && grep -qx 'Error: asset rejected' "$O"; then ok
else bad P9d2-explained-failure-not-cap "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# P9e: the cap sentence on stdout alone short-circuits like the stderr one
rc=0; L="$TMP/cpt9e"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="" FAKE_PUSH_CODE_FAIL="$HINT_TAG" FAKE_PUSH_CODE_STDOUT='{"message":"A shop may only have 100 themes"}' \
  -- create --name "PREVIEW-I5" --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=theme_limit — store is at its theme cap.*re-run, or re-run with --reuse$' "$O" && ! grep -q 'push_code_failed' "$O"; then ok
else bad P9e-theme-limit-stdout "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# P9e2: the same cap sentence on a --reuse run never offers --reuse again
rc=0; L="$TMP/cpt9e2"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="" FAKE_PUSH_CODE_FAIL="$HINT_TAG" FAKE_PUSH_CODE_STDOUT='{"message":"A shop may only have 100 themes"}' \
  -- create --name "PREVIEW-I5" --reuse --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=theme_limit — store is at its theme cap.*delete an old theme and re-run$' "$O" && ! grep -q 'with --reuse' "$O"; then ok
else bad P9e2-theme-limit-reuse-run "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P10 (pin): refresh onto a non-live theme pushes CODE only and never touches settings
rc=0; L="$TMP/cpt10"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" \
   && [ "$(cpt_calls 'theme pull' "$L")" -eq 0 ] \
   && ! grep -q -- '--only' "$L"; then ok
else bad P10-refresh-code-only "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi
# P10b: a bare numeric id is `--theme <id>` for refresh (the skill routes "a bare theme id → refresh")
rc=0; L="$TMP/cpt10b"; : > "$L"
run_cpt "$L" NO=1 -- refresh 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && grep -q 'argv=theme push.*--theme 555' "$L"; then ok
else bad P10b-refresh-bare-id "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi
# P10c: the same id twice is one id; two different ids are refused before any push
rc=0; L="$TMP/cpt10c"; : > "$L"
run_cpt "$L" NO=1 -- refresh 555 --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P10c-refresh-bare-id-same "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt10d"; : > "$L"
run_cpt "$L" NO=1 -- refresh 555 --theme 556 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=theme_id_conflict positional=555 theme=556 ' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P10d-refresh-id-conflict "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(tr '\n' ';' < "$L")"; fi
# P10e: a non-numeric positional, and a bare id on another mode, stay unknown args
rc=0; L="$TMP/cpt10e"; : > "$L"
run_cpt "$L" NO=1 -- refresh 555x --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=unknown arg: 555x ' "$O"; then ok
else bad P10e-refresh-non-numeric "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt10f"; : > "$L"
run_cpt "$L" NO=1 -- pin 555 || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=unknown arg: 555 ' "$O"; then ok
else bad P10f-pin-bare-id-refused "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P13 (pin): `--reuse` with NO name match creates a new unpublished theme (the ambiguity count and
# the id filter must not abort the run on the empty set under `set -euo pipefail`)
rc=0; L="$TMP/cpt13"; : > "$L"
run_cpt "$L" NO=1 -- create --name "PREVIEW-NEW" --reuse --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^reused=false$' "$O" \
   && grep -q 'argv=theme push --store acme-dev --unpublished --theme PREVIEW-NEW ' "$L"; then ok
else bad P13-reuse-no-match "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P11 (bug): when `theme list` itself fails the role is unknown — an id no workspace records as
# session-theme is REFUSED (the live-theme guard cannot clear it), nothing pushed
rc=0; L="$TMP/cpt11"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=refresh_unverifiable theme=555 store=acme-dev' "$O" \
   && grep -q '^hint=.*--allow-unverified' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P11-list-outage-refresh-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P11b: --allow-unverified is the developer's override — the push proceeds without the store check
rc=0; L="$TMP/cpt11b"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- refresh --theme 555 --no-build --allow-unverified || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && ! grep -q 'error=' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P11b-list-outage-allow-unverified "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P11c/P11d: an id some workspace under .claude/tasks records as `session-theme:` is the routine
# refresh target and proceeds under the outage without any flag — matched as a whole id, so a
# recorded 555 does not clear 5550
mkdir -p "$CPTD/repo/.claude/tasks/ABC-1"
printf -- '- 2026-09-06 session-theme: 555 ([ABC-1] Kever) https://acme-dev.myshopify.com/?preview_theme_id=555\n' > "$CPTD/repo/.claude/tasks/ABC-1/notes.md"
rc=0; L="$TMP/cpt11c"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P11c-list-outage-session-theme-proceeds "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt11d"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- refresh --theme 5550 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=refresh_unverifiable theme=5550 ' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P11d-list-outage-other-id-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# P11e/P11f (bug): valid JSON naming NO theme is an outage too — a store always lists its live
# theme — so it must not clear every id through the "absent id proceeds" branch; the recorded
# session theme still refreshes
rc=0; L="$TMP/cpt11e"; : > "$L"
run_cpt "$L" FAKE_LIST='{"themes":[]}' -- refresh --theme 5550 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=refresh_unverifiable theme=5550 ' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P11e-empty-listing-refresh-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt11f"; : > "$L"
run_cpt "$L" FAKE_LIST='[]' -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P11f-empty-listing-session-theme-proceeds "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rm -rf "$CPTD/repo/.claude"
# P11g: a theme kept in a subdirectory runs from there, and the workspace sits at the repo root —
# the recorded session theme is found there too
CPTS="$TMP/cptsub"; mkdir -p "$CPTS/.claude/tasks/ABC-1"; cp -R "$CPTD/repo" "$CPTS/theme"
git -C "$CPTS" init -q
printf -- '- 2026-09-06 session-theme: 555 ([ABC-1] Kever)\n' > "$CPTS/.claude/tasks/ABC-1/notes.md"
rc=0; L="$TMP/cpt11g"; : > "$L"
run_cpt_at "$CPTS/theme" "$CPTD/shim:$PATH" "$L" FAKE_LIST_FAIL=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P11g-session-theme-at-repo-root "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P11h (bug): refresh with no --store goes to the store the theme's session-theme: line records,
# not the toml's; --store and $SHOPIFY_STORE still win; a malformed recorded store is ignored
mkdir -p "$CPTD/repo/.claude/tasks/ABC-9"
printf -- '- 2026-11-26 session-theme: 4242 ([ABC-9] LM) store=acme-dev brand=x\n- 2026-11-27 session-theme: 4242 ([ABC-9] LM) store=acme-lm brand=la-mer\n- 2026-11-27 session-theme: 4343 store=bad!store\n' \
  > "$CPTD/repo/.claude/tasks/ABC-9/notes.md"
L11H='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":4242,"name":"[ABC-9] LM","role":"unpublished"},{"id":4343,"name":"x","role":"unpublished"},{"id":999,"name":"Live Theme","role":"live"}]'
for c in "rec:acme-lm:refresh --theme 4242" "pos:acme-lm:refresh 4242" "flag:acme-dev:refresh --theme 4242 --store acme-dev" \
         "env:acme-uk:refresh --theme 4242" "bad:acme-dev:refresh --theme 4343"; do
  tag="${c%%:*}"; rest="${c#*:}"; want="${rest%%:*}"; args="${rest#*:}"
  ex=(); [ "$tag" != env ] || ex=(SHOPIFY_STORE=acme-uk SHOPIFY_CLI_THEME_TOKEN=shptka_uk)
  rc=0; L="$TMP/cpt11h-$tag"; : > "$L"
  run_cpt "$L" FAKE_LIST="$L11H" ${ex[@]+"${ex[@]}"} -- $args --no-build || rc=$?
  if [ "$rc" -eq 0 ] && grep -qx "store=$want" "$O" && [ "$(cpt_calls "theme push --store $want " "$L")" -eq 1 ]; then ok
  else bad "P11h-refresh-recorded-store[$tag]" "rc=$rc out=$(head -c 300 "$O" | tr '\n' ' ') calls=$(grep argv= "$L" | tr '\n' ';')"; fi
done
# …and a recorded store that does not list the id names where the store came from
rc=0; L="$TMP/cpt11h-nf"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"}]' -- refresh --theme 4242 --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=theme_not_found theme=4242 store=acme-lm (the session-theme: 4242 line in \.claude/tasks/\*/notes\.md) — ' "$O"; then ok
else bad P11h-refresh-recorded-store-not-found "rc=$rc out=$(head -c 300 "$O" | tr '\n' ' ')"; fi
rm -rf "$CPTD/repo/.claude"

# P12 (pin): a CRLF toml — the quoted value stops at the closing quote and a bare one drops the CR,
# so the digits assertion cannot turn a Windows-edited config into a hard failure
printf '[environments.development]\r\nstore = "acme-dev"\r\ntheme = 111\r\npassword = "shptka_fixture1234"\r\n' > "$CPTD/toml/crlf.toml"
rc=0; L="$TMP/cpt12"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/crlf.toml" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-dev$' "$O" && grep -q '^dev_theme_id=111$' "$O"; then ok
else bad P12-toml-crlf "rc=$rc out=$(tr '\n' ';' < "$O" | tr -d '\r')"; fi

# P14 (F3): an early exit kills the in-flight pull WITHOUT leaking the shell's own "Terminated: 15"
# job report into the script's output, and leaves nothing behind in $TMPDIR. The leftover check only
# means something because every temp path is built from an explicit $TMPDIR template — BSD mktemp
# ignores the variable otherwise, and the assertion would pass with cleanup deleted.
CPTT="$TMP/cpt-tmpdir"; mkdir -p "$CPTT"
rc=0; L="$TMP/cpt14"; : > "$L"
run_cpt "$L" TMPDIR="$CPTT" FAKE_PULL_SLEEP=3 -- create --name "PREVIEW-J" --build-script failbuild || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_failed' "$O" \
   && ! grep -qi 'terminated' "$O" "$E" \
   && [ "$(ls -A "$CPTT" | wc -l | tr -d ' ')" -eq 0 ]; then ok
else bad P14-early-exit-clean "rc=$rc out=$(tr '\n' ';' < "$O") err=$(tr '\n' ';' < "$E") left=$(ls -A "$CPTT" | tr '\n' ' ')"; fi

# P14b (bug): the same early exit against a CLI that IGNORES SIGTERM. `kill` + an unbounded `wait`
# holds the process for the rest of the pull — the report is already on stdout, but the caller
# blocks on process exit, so a 1 s failure reads as a multi-minute one.
CPTT2="$TMP/cpt-tmpdir2"; mkdir -p "$CPTT2"
rc=0; L="$TMP/cpt14b"; : > "$L"
t0=$(date +%s)
run_cpt "$L" TMPDIR="$CPTT2" FAKE_PULL_STUBBORN=1 FAKE_PULL_SLEEP=8 -- create --name "PREVIEW-K" --build-script failbuild || rc=$?
elapsed=$(( $(date +%s) - t0 ))
if [ "$rc" -ne 0 ] && grep -q 'error=build_failed' "$O" && [ "$elapsed" -le 3 ] \
   && [ "$(ls -A "$CPTT2" | wc -l | tr -d ' ')" -eq 0 ]; then ok
else bad P14b-stubborn-pull-bounded "rc=$rc elapsed=${elapsed}s left=$(ls -A "$CPTT2" | tr '\n' ' ')"; fi

# P15 (F3 pin): the pull must still be RUNNING when the build ends — that overlap IS the speedup, and
# nothing else in the suite can tell it apart from a pull that completed before the build started
rc=0; L="$TMP/cpt15"; : > "$L"; PM="$TMP/cpt15.start"; PD="$TMP/cpt15.done"; rm -f "$PM" "$PD"
run_cpt "$L" CPT_PULL_MARK="$PM" CPT_PULL_DONE="$PD" FAKE_PULL_SLEEP=2 \
  -- create --name "PREVIEW-L" --build-script overlap || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^built=yes$' "$O" && [ -f "$PD" ]; then ok
else bad P15-pull-still-running-at-build-end "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# P16 (bug): a `theme list` that comes back UNREADABLE (the CLI prints a deprecation/upgrade banner
# before the JSON — the shape json_field is written tolerantly for) must not disarm the live-theme
# guard. A positive match is impossible on a document jq cannot parse, so "no role" means UNKNOWN.
BANNER_LIST='Upgrade available: run `npm i -g @shopify/cli`
[{"id":999,"name":"Live Theme","role":"live"},{"id":111,"name":"[DEV] Kever","role":"development"},{"id":555,"name":"[ABC-1] Kever","role":"unpublished"}]'
rc=0; L="$TMP/cpt16"; : > "$L"
run_cpt "$L" FAKE_LIST="$BANNER_LIST" -- refresh --theme 999 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=live_theme_write_refused' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P16-banner-live-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P16b: the banner does not break the ordinary lookups either
rc=0; L="$TMP/cpt16b"; : > "$L"
run_cpt "$L" FAKE_LIST="$BANNER_LIST" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P16b-banner-nonlive-ok "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P16d (bug): noise glued to the JSON's OWN line (an oclif spinner artifact `⠋ Fetching themes\r[…`,
# stray ANSI under FORCE_COLOR) — the salvage is byte-anchored, so this parses instead of turning
# into a cli_list_unreadable lockout on a perfectly healthy store
rc=0; L="$TMP/cpt16d"; : > "$L"
run_cpt "$L" FAKE_LIST='Fetching themes... [{"id":999,"name":"Live Theme","role":"live"},{"id":111,"name":"[DEV] Kever","role":"development"},{"id":555,"name":"[ABC-1] Kever","role":"unpublished"}]' \
  -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P16d-sameline-noise-salvaged "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P16c: a listing that came back and is not JSON at all is refused as unreadable — a different
# refusal from the EMPTY listing (P11: the call failed, refresh_unverifiable), and one no flag lifts
rc=0; L="$TMP/cpt16c"; : > "$L"
run_cpt "$L" FAKE_LIST='<html>503 Service Unavailable</html>' -- refresh --theme 111 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=cli_list_unreadable' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P16c-unreadable-list-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P17 (bug): the same unreadable listing on the --reuse path. "No match" out of a document we cannot
# parse is not "the theme does not exist" — creating here adds a SECOND theme with that name, which
# the ambiguity guard then blocks on every later run until a human deletes one in the admin.
rc=0; L="$TMP/cpt17"; : > "$L"
run_cpt "$L" FAKE_LIST='<html>503</html>' -- create --name "PREVIEW-M" --reuse --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=cli_list_unreadable' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P17-reuse-unreadable-list "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P17b (bug): a name that DOES match, listed with a non-numeric id — the digit filter drops it, and
# a silent "no match" would again create a duplicate. Fail loudly instead.
rc=0; L="$TMP/cpt17b"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":"gid://shopify/OnlineStoreTheme/700","name":"PREVIEW-N","role":"unpublished"}]' \
  -- create --name "PREVIEW-N" --reuse --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=unusable_theme_id' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P17b-nonnumeric-id "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P17c (bug): a listing that never ANSWERED on the --reuse path — "no match" out of nothing used to
# fall into the create path and stack a second same-named theme, which ambiguous_name then blocks
# for good. Refused; --allow-unverified (P17d) is the developer's way through.
rc=0; L="$TMP/cpt17c"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- create --name "PREVIEW-X" --reuse --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=reuse_unverifiable name="PREVIEW-X"' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P17c-list-outage-reuse-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi
rc=0; L="$TMP/cpt17d"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- create --name "PREVIEW-X" --reuse --no-build --allow-unverified || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^reused=false$' "$O"; then ok
else bad P17d-list-outage-reuse-allow-unverified "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P18 (pin): every alternative of the drift pattern has its own fixture, so the pattern cannot be
# narrowed back without a red case; and a non-drift failure still reports a REAL cause= line, never
# the placeholder — that field is what the caller acts on
drift_case() { # drift_case <label> <stderr line> <expected error code>
  local lrc=0
  run_cpt "$TMP/cptdrift" FAKE_PUSH_ONLY_FAIL="$2" -- create --name "PREVIEW-DR" --no-build || lrc=$?
  if [ "$lrc" -ne 0 ] && grep -q "^error=$3\$" "$O" && grep -qF "cause=$2" "$O"; then ok
  else bad "$1" "rc=$lrc want=$3 out=$(head -2 "$O" | tr '\n' ';')"; fi
}
drift_case P18a-drift-must-be-defined 'sections.hero: the setting "x" must be defined' settings_drift
drift_case P18b-drift-invalid-value   'Invalid value for setting "layout"' settings_drift
drift_case P18c-drift-not-synced      'templates/product.json could not be synced' settings_drift
drift_case P18d-drift-invalid-section 'Invalid section type "custom-hero" in templates/product.json' settings_drift
drift_case P18e-drift-missing-type    "Section type 'hero' does not exist in this theme" settings_drift
drift_case P18f-drift-invalid-setting "Invalid setting 'foo' in config/settings_data.json" settings_drift
drift_case P18g-transient-real-cause  'Error: socket hang up' overlay_push_failed
drift_case P18h-auth-real-cause       'ERROR: [API] Invalid API key or access token' overlay_push_failed
drift_case P18i-unworded-real-cause   'Request rejected by the upstream proxy' overlay_push_failed

# P19 (pin): a refusal must land BEFORE the build — a refusal a developer waited several minutes of
# npm for is the whole reason the reuse/live block was moved above run_build
rc=0; L="$TMP/cpt19"; : > "$L"; BM="$TMP/cpt19.build"; rm -f "$BM"
run_cpt "$L" CPT_BUILD_MARK="$BM" -- create --name "Live Theme" --reuse --build-script markbuild || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=live_theme_write_refused' "$O" && [ ! -f "$BM" ]; then ok
else bad P19-refusal-before-build "rc=$rc built=$([ -f "$BM" ] && echo yes || echo no) out=$(head -c 120 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt19b"; : > "$L"; rm -f "$BM"
run_cpt "$L" CPT_BUILD_MARK="$BM" FAKE_LIST='[{"id":301,"name":"PREVIEW-DUP","role":"unpublished"},{"id":302,"name":"PREVIEW-DUP","role":"unpublished"}]' \
  -- create --name "PREVIEW-DUP" --reuse --build-script markbuild || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=ambiguous_name' "$O" && [ ! -f "$BM" ]; then ok
else bad P19b-ambiguous-before-build "rc=$rc built=$([ -f "$BM" ] && echo yes || echo no)"; fi

# ------------------------------- create-preview-theme.sh --build-script: never a shell --
# The preview-theme and worktree skills pre-approve this script's whole argv, so the build target
# has to be a package.json script NAME run as argv: a value that reached a shell would be
# arbitrary execution with no permission prompt. Each case below proves the refusal lands before
# any store call AND that its payload never ran (the marker file is the only witness — an `error=`
# line alone would still be printed by a script that executed the payload first).

# P19c: the old `--build-cmd "<cmd>"` escape hatch is gone, and gone LOUDLY — silently ignoring it
# would leave every caller that still passes one building the wrong thing
rc=0; L="$TMP/cpt19c"; : > "$L"; INJ="$TMP/cpt19c.pwned"; rm -f "$INJ"
run_cpt "$L" NO=1 -- create --name "PREVIEW-BC" --build-cmd ": > $INJ" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=unknown arg: --build-cmd' "$O" && [ ! -f "$INJ" ] \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19c-build-cmd-rejected "rc=$rc pwned=$([ -f "$INJ" ] && echo yes || echo no) out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P19d: a name carrying shell metacharacters is refused before the store is touched
rc=0; L="$TMP/cpt19d"; : > "$L"; INJ="$TMP/cpt19d.pwned"; rm -f "$INJ"
run_cpt "$L" NO=1 -- create --name "PREVIEW-BS1" --build-script "build; : > $INJ" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=bad_build_script' "$O" && [ ! -f "$INJ" ] \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19d-build-script-metachars "rc=$rc pwned=$([ -f "$INJ" ] && echo yes || echo no) out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P19e: …and so is a command substitution, which an `eval` would run before it ever looked at it
rc=0; L="$TMP/cpt19e"; : > "$L"; INJ="$TMP/cpt19e.pwned"; rm -f "$INJ"
run_cpt "$L" NO=1 -- create --name "PREVIEW-BS2" --build-script "\$(: > $INJ)" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=bad_build_script' "$O" && [ ! -f "$INJ" ] \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19e-build-script-substitution "rc=$rc pwned=$([ -f "$INJ" ] && echo yes || echo no) out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P19ee: a dash-leading value is a flag for `npm run`, not a script name — refused as well
rc=0; L="$TMP/cpt19ee"; : > "$L"
run_cpt "$L" NO=1 -- create --name "PREVIEW-BS2b" --build-script -f || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=bad_build_script' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19ee-build-script-leading-dash "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P19f: a well-formed name that package.json does not define is refused before the push, not left
# to `npm run` after the theme already exists
rc=0; L="$TMP/cpt19f"; : > "$L"
run_cpt "$L" NO=1 -- create --name "PREVIEW-BS3" --build-script nope || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_script_missing (nope)' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ] && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad P19f-build-script-missing "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# P19g: with no flag at all the build is `npm run build` — argv, and the package.json script
rc=0; L="$TMP/cpt19g"; : > "$L"; BM="$TMP/cpt19g.build"; rm -f "$BM"
run_cpt "$L" CPT_BUILD_MARK="$BM" -- create --name "PREVIEW-BD" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^npm=run build$' "$L" && [ -f "$BM" ] && grep -q '^built=yes$' "$O"; then ok
else bad P19g-default-build-script "rc=$rc built=$([ -f "$BM" ] && echo yes || echo no) log=$(grep '^npm=' "$L" | tr '\n' ';') out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P19h/P19i: refresh takes the same flag and owes the same two refusals — its own arg loop, so a
# fix applied to create alone leaves this path executing whatever it is handed
rc=0; L="$TMP/cpt19h"; : > "$L"; INJ="$TMP/cpt19h.pwned"; rm -f "$INJ"
run_cpt "$L" NO=1 -- refresh --theme 111 --build-script "build; : > $INJ" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=bad_build_script' "$O" && [ ! -f "$INJ" ] \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19h-refresh-build-script-metachars "rc=$rc pwned=$([ -f "$INJ" ] && echo yes || echo no) out=$(head -c 160 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt19i"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 111 --build-script nope || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_script_missing (nope)' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad P19i-refresh-build-script-missing "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# ------------------------- create-preview-theme.sh: a checkout with no ./package.json --
# A plain theme repo has nothing to build, and refusing there (`build_script_missing`) blocked the
# push over a build that does not exist. The build is SKIPPED instead and the working tree ships;
# an EXPLICIT --build-script still refuses, because a build the caller asked for and we cannot run
# must not be silently dropped. Two fixture repos, both carrying the same toml and theme dirs as
# $CPTD/repo: one without package.json at all, one whose package.json lacks the default script.
CPTNP="$CPTD/repo-nopkg"; CPTNS="$CPTD/repo-noscript"
for d in "$CPTNP" "$CPTNS"; do
  # the `.git` is the repo boundary the package.json walk-up stops at: without it the skip cases
  # would answer about whatever sits above the harness's temp dir on the developer's machine
  mkdir -p "$d/assets" "$d/sections" "$d/.git"
  cp "$CPTD/repo/assets/app.css" "$d/assets/"
  cp "$CPTD/repo/sections/main-product.liquid" "$d/sections/"
  cp "$CPTD/repo/shopify.theme.toml" "$d/"
done
printf '{"name":"cpt-noscript","private":true,"scripts":{"lint":"true"}}\n' > "$CPTNS/package.json"

# P19j: create with no flags in a package.json-less checkout skips the build and still pushes,
# saying so in both the built= key and one warn= line (npm is never invoked)
rc=0; L="$TMP/cpt19j"; : > "$L"
run_cpt_at "$CPTNP" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-NP" || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=skipped_no_package_json$' "$O" \
   && [ "$(grep -c '^warn=build_skipped_no_package_json' "$O")" -eq 1 ] \
   && [ "$(cpt_calls 'theme push' "$L")" -ge 1 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19j-create-no-package-json-skips "rc=$rc out=$(tr '\n' ';' < "$O") npm=$(grep '^npm=' "$L" | tr '\n' ';')"; fi

# P19k: and it needs no node — the package.json lookup is what node was for, so a host without it
# must still get the preview (T42's pattern, same helper).
NONODE="$TMP/cpt-nonode-bin"
path_without "$NONODE" node \
  jq mktemp sed awk grep cat cp mv rm mkdir find sleep tail head tr sort uniq wc cmp \
  chmod touch date basename dirname stat env ls bash sh
if ( PATH="$CPTD/shim:$NONODE"; command -v node >/dev/null 2>&1 ); then
  bad P19k-no-node-path "the no-node PATH still resolves node — the case below would prove nothing"
else
  rc=0; L="$TMP/cpt19k"; : > "$L"
  run_cpt_at "$CPTNP" "$CPTD/shim:$NONODE" "$L" NO=1 -- refresh --theme 555 || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^built=skipped_no_package_json$' "$O" \
     && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
  else bad P19k-refresh-no-node-skips "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
fi

# P19l/P19m: an EXPLICIT --build-script in the same checkout is refused before the store instead —
# both arg loops, since each mode parses the flag on its own
rc=0; L="$TMP/cpt19l"; : > "$L"
run_cpt_at "$CPTNP" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-NP2" --build-script build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_script_missing (build)' "$O" && grep -q 'no ./package.json' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19l-create-explicit-script-no-package-json "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt19m"; : > "$L"
run_cpt_at "$CPTNP" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --build-script build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_script_missing (build)' "$O" && grep -q 'no ./package.json' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19m-refresh-explicit-script-no-package-json "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P19n: --no-build is unchanged — it never looked at package.json, so its verdict stays `skipped`
# and carries no warn line (a caller reading built= must be able to tell the two apart)
rc=0; L="$TMP/cpt19n"; : > "$L"
run_cpt_at "$CPTNP" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=skipped$' "$O" && ! grep -q 'no_package_json' "$O" \
   && ! grep -q '^npm=' "$L"; then ok
else bad P19n-no-build-unchanged "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P19o: the other half of the split — a package.json that EXISTS without the script is still the
# refusal, before the store. Only "no package.json at all" is the skip.
rc=0; L="$TMP/cpt19o"; : > "$L"
run_cpt_at "$CPTNS" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-NS" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_script_missing (build)' "$O" \
   && grep -q 'scripts' "$O" && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad P19o-package-json-without-script "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P19p (bug): the wrong directory is not a build question. A cwd with no theme directory must be
# refused before the store — assemble_theme would hand `theme push` an empty root, and a code push
# carries no --nodelete, so the theme would be stripped. `theme` (not `theme push`) in the call
# count: the guard runs before the listing too, so NOTHING may reach the CLI.
CPTWD="$TMP/cpt-wrongdir"; mkdir -p "$CPTWD"
rc=0; L="$TMP/cpt19p"; : > "$L"
run_cpt_at "$CPTWD" "$CPTD/shim:$PATH" "$L" NO=1 TOML_PATH="$CPTNP/shopify.theme.toml" \
  -- refresh --theme 555 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=not_a_theme_checkout' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19p-wrong-directory-refused "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') calls=$(cpt_calls 'theme' "$L")"; fi
# and the same for `create`, which reaches the push through its own path
rc=0; L="$TMP/cpt19p2"; : > "$L"
run_cpt_at "$CPTWD" "$CPTD/shim:$PATH" "$L" NO=1 TOML_PATH="$CPTNP/shopify.theme.toml" \
  -- create --name "PREVIEW-WD" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=not_a_theme_checkout' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19p2-wrong-directory-create-refused "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi

# P19p3/P19p4 (bug): --no-build must not smuggle an empty push root past that guard. The
# refusal is about the directory, so it lands in both modes with the flag on — a cwd carrying only
# the toml (one `cd` too far, or the toml's own directory) is exactly where that happens.
CPTWDT="$TMP/cpt-wrongdir-toml"; mkdir -p "$CPTWDT"; cp "$CPTNP/shopify.theme.toml" "$CPTWDT/"
rc=0; L="$TMP/cpt19p3"; : > "$L"
run_cpt_at "$CPTWDT" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=not_a_theme_checkout' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad P19p3-no-build-wrong-directory-refresh "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') calls=$(cpt_calls 'theme' "$L")"; fi
rc=0; L="$TMP/cpt19p4"; : > "$L"
run_cpt_at "$CPTWDT" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-WDNB" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=not_a_theme_checkout' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad P19p4-no-build-wrong-directory-create "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi

# P19p5 (bug): a package.json buys no way past it either — the directory refusal is settled before
# the build decision, so a buildable cwd with no theme dirs must still be refused, and with no
# build run.
CPTWDP="$TMP/cpt-wrongdir-pkg"; mkdir -p "$CPTWDP"; cp "$CPTNP/shopify.theme.toml" "$CPTWDP/"
printf '{"name":"cpt-wrongdir","private":true,"scripts":{"build":"true"}}\n' > "$CPTWDP/package.json"
rc=0; L="$TMP/cpt19p5"; : > "$L"
run_cpt_at "$CPTWDP" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-WDP" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=not_a_theme_checkout' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19p5-package-json-wrong-directory "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') npm=$(grep -c '^npm=' "$L")"; fi

# P19q: "no package.json" means no such entry at all. One that is present but not a regular file
# (a directory here) keeps the node-driven refusal it had before the skip existed — the skip may
# not be reached by anything the old code would have refused.
CPTPD="$TMP/cpt-pkgdir"; mkdir -p "$CPTPD/assets" "$CPTPD/sections" "$CPTPD/package.json"
cp "$CPTD/repo/assets/app.css" "$CPTPD/assets/"; cp "$CPTD/repo/shopify.theme.toml" "$CPTPD/"
rc=0; L="$TMP/cpt19q"; : > "$L"
run_cpt_at "$CPTPD" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_script_missing (build)' "$O" \
   && ! grep -q 'skipped_no_package_json' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P19q-package-json-not-a-file "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi

# P19r (bug): "no ./package.json" also describes a run started in a SUBDIRECTORY of a project whose
# package.json sits above it — the build exists and was skipped, so the push would ship an unbuilt
# subtree. That is the refusal it was before the skip existed, naming the directory to run from.
CPTSUB="$TMP/cpt-monorepo"; mkdir -p "$CPTSUB/.git" "$CPTSUB/theme/assets" "$CPTSUB/theme/sections"
printf '{"name":"cpt-monorepo","private":true,"scripts":{"build":"true"}}\n' > "$CPTSUB/package.json"
cp "$CPTD/repo/assets/app.css" "$CPTSUB/theme/assets/"
cp "$CPTD/repo/sections/main-product.liquid" "$CPTSUB/theme/sections/"
cp "$CPTD/repo/shopify.theme.toml" "$CPTSUB/theme/"
# the walk is physical (as project-profile.sh's is), so the path it names is the physical one —
# the sim's own temp root already lives under a symlink on macOS (/var -> /private/var)
CPTSUB_P="$(cd "$CPTSUB" && pwd -P)"
rc=0; L="$TMP/cpt19r"; : > "$L"
run_cpt_at "$CPTSUB/theme" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-SUB" || rc=$?
if [ "$rc" -ne 0 ] && grep -q "error=build_script_missing (build)" "$O" \
   && grep -qF "./package.json is at $CPTSUB_P" "$O" \
   && ! grep -q 'skipped_no_package_json' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19r-package-json-in-ancestor "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi

# P19r2 (bug): the same subdirectory reached through a SYMLINK. A logical walk tests the link's
# parent, finds no package.json, and pushes the unbuilt subtree; symlinked project roots are
# ordinary (/Users/x/work -> /Volumes/…), so the answer must not depend on the route taken.
CPTSUBL="$TMP/cpt-monorepo-link"; ln -s "$CPTSUB/theme" "$CPTSUBL"
rc=0; L="$TMP/cpt19r2"; : > "$L"
run_cpt_at "$CPTSUBL" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 || rc=$?
if [ "$rc" -ne 0 ] && grep -q "error=build_script_missing (build)" "$O" \
   && grep -qF "./package.json is at $CPTSUB_P" "$O" \
   && ! grep -q 'skipped_no_package_json' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19r2-package-json-in-ancestor-via-symlink "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi

# P19s: a package.json that is a DANGLING symlink is a broken project, not a project without one —
# the entry exists, so the skip may not claim it (it kept the node-driven refusal before the skip).
CPTPL="$TMP/cpt-pkglink"; mkdir -p "$CPTPL/assets" "$CPTPL/sections"
cp "$CPTD/repo/assets/app.css" "$CPTPL/assets/"
cp "$CPTD/repo/sections/main-product.liquid" "$CPTPL/sections/"
cp "$CPTD/repo/shopify.theme.toml" "$CPTPL/"; ln -s ./nowhere.json "$CPTPL/package.json"
rc=0; L="$TMP/cpt19s"; : > "$L"
run_cpt_at "$CPTPL" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=build_script_missing (build)' "$O" \
   && ! grep -q 'skipped_no_package_json' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P19s-package-json-dangling-symlink "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi

# P19t-P19w (bug): a fresh worktree has package.json but no node_modules, and its build died in Node's
# resolver as a bare build_failed of stack frames. Dependencies + no node_modules here or above → a
# named refusal before the store and the build; no dependencies, or --no-build, skips the check.
CPTNM="$TMP/cpt-nomods"; mkdir -p "$CPTNM/assets" "$CPTNM/sections" "$CPTNM/.git"
cp "$CPTD/repo/assets/app.css" "$CPTNM/assets/"
cp "$CPTD/repo/sections/main-product.liquid" "$CPTNM/sections/"
cp "$CPTD/repo/shopify.theme.toml" "$CPTNM/"
printf '{"name":"cpt-nomods","private":true,"scripts":{"build":"%s"},"devDependencies":{"vite":"5.0.0"}}\n' "$CPTD/markbuild.sh" > "$CPTNM/package.json"
rc=0; L="$TMP/cpt19t"; : > "$L"; BM="$TMP/cpt19t.built"; rm -f "$BM"
run_cpt_at "$CPTNM" "$CPTD/shim:$PATH" "$L" NO=1 CPT_BUILD_MARK="$BM" -- refresh --theme 555 || rc=$?
if [ "$rc" -eq 1 ] && grep -qF "error=no_node_modules ($(cd "$CPTNM" && pwd -P)) — " "$O" && grep -q 'npm ci' "$O" \
   && [ ! -f "$BM" ] && ! grep -q '^npm=' "$L" && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad P19t-no-node-modules-refused "rc=$rc out=$(head -c 300 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
rc=0; L="$TMP/cpt19u"; : > "$L"
run_cpt_at "$CPTNM" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-NM" || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=no_node_modules ' "$O" && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad P19u-create-no-node-modules-refused "rc=$rc out=$(head -c 300 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt19v"; : > "$L"
run_cpt_at "$CPTNM" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=skipped$' "$O" && ! grep -q 'no_node_modules' "$O"; then ok
else bad P19v-no-build-skips-node-modules-check "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# an install in an ancestor is what Node would resolve from, so it counts
mkdir -p "$CPTNM/node_modules" "$TMP/cpt-nomods-up/node_modules" "$TMP/cpt-nomods-up/theme/.git"
cp -R "$CPTNM/assets" "$CPTNM/sections" "$CPTNM/shopify.theme.toml" "$CPTNM/package.json" "$TMP/cpt-nomods-up/theme/"
rc=0; L="$TMP/cpt19w"; : > "$L"; BM="$TMP/cpt19w.built"; rm -f "$BM"
run_cpt_at "$TMP/cpt-nomods-up/theme" "$CPTD/shim:$PATH" "$L" NO=1 CPT_BUILD_MARK="$BM" -- refresh --theme 555 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=yes$' "$O" && [ -f "$BM" ]; then ok
else bad P19w-ancestor-node-modules-builds "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
# no dependencies at all: nothing to install, so the build runs without node_modules
printf '{"name":"cpt-nodeps","private":true,"scripts":{"build":"%s"},"dependencies":{}}\n' "$CPTD/markbuild.sh" > "$CPTNM/package.json"
rmdir "$CPTNM/node_modules"
rc=0; L="$TMP/cpt19x"; : > "$L"; BM="$TMP/cpt19x.built"; rm -f "$BM"
run_cpt_at "$CPTNM" "$CPTD/shim:$PATH" "$L" NO=1 CPT_BUILD_MARK="$BM" -- refresh --theme 555 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=yes$' "$O" && [ -f "$BM" ] && grep -q '^npm=run build$' "$L"; then ok
else bad P19x-no-dependencies-builds "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# P20 (bug): the project's own credential wins over an ambient $SHOPIFY_CLI_THEME_TOKEN — a token
# exported for another project would otherwise authenticate this repo's pushes against that store
rc=0; L="$TMP/cpt20"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_STALE_OTHER_PROJECT -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^token=shptka_fixture1234$' "$L"; then ok
else bad P20-toml-token-wins "rc=$rc log=$(tr '\n' ';' < "$L")"; fi

# P20b: with no token in the toml at all the env var is the escape hatch (a credential this file
# cannot supply), so the run still authenticates instead of hard-stopping
printf "[environments.development]\nstore = 'acme-dev'\ntheme = '111'\n" > "$CPTD/toml/notoken.toml"
rc=0; L="$TMP/cpt20b"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/notoken.toml" SHOPIFY_CLI_THEME_TOKEN=shptka_from_env -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^token=shptka_from_env$' "$L"; then ok
else bad P20b-env-token-fallback "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P20c: no token anywhere — the file scan matches nothing, which is neither a silent set -e abort
# inside the shared helper nor a refusal: the CLI's logged-in session authenticates, the token var
# is not exported at all, and the output says so right after the store line
rc=0; L="$TMP/cpt20c"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/notoken.toml" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -A1 '^store=acme-dev$' "$O" | grep -q '^auth=cli-session$' \
   && [ "$(cpt_calls 'theme list' "$L")" -eq 1 ] && ! grep '^token=' "$L" | grep -qv '^token=<unset>$'; then ok
else bad P20c-no-token-cli-session "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi
# P20d: a token run says nothing about auth — auth= is the session's line only
rc=0; L="$TMP/cpt20d"; : > "$L"
run_cpt "$L" NO=1 -- info || rc=$?
if [ "$rc" -eq 0 ] && ! grep -q '^auth=' "$O"; then ok
else bad P20d-token-run-no-auth-line "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P21 (bug): `shopify --store` documents the https:// URL form as valid and real tomls carry it —
# it is normalized, not refused
printf '[environments.development]\nstore = "https://acme-dev.myshopify.com"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$CPTD/toml/url.toml"
rc=0; L="$TMP/cpt21"; : > "$L"
run_cpt "$L" TOML_PATH="$CPTD/toml/url.toml" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-dev\.myshopify\.com$' "$O" \
   && grep -q 'argv=theme list --store acme-dev\.myshopify\.com --json' "$L"; then ok
else bad P21-store-url-form "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P22 (bug): `refresh --theme <NAME>` is refused before any CLI call — the CLI would resolve a name
# to ANY theme (the published one included), but assert_not_live vets by id, so a name target would
# sail past the guard with role="" and push branch code onto the storefront
rc=0; L="$TMP/cpt22"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme "Live Theme" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=invalid_theme_id' "$O" \
   && [ "$(grep -c 'argv=' "$L")" -eq 0 ]; then ok
else bad P22-refresh-name-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P23 (bug): an object that matches the id but carries NO role must refuse, not clear — jq's literal
# `null` (or a role key renamed by list-shape drift) would otherwise satisfy neither guard branch
# and wave through every target, the published theme included
rc=0; L="$TMP/cpt23"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":555,"name":"X"}]' -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=live_role_unreadable' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P23-roleless-id-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P23b (bug): `refresh` onto an id ABSENT from a readable listing — what a DELETED preview theme
# looks like. It used to build, push, and learn the truth from the CLI's boxed "No themes on the
# store … match the ID" behind error=refresh_push_failed, which reads like a push that may have
# landed. The pin branch already makes this call; refresh makes it too, before the build (no
# --no-build here: `npm=` absent is the proof the refusal came first).
rc=0; L="$TMP/cpt23b"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":222,"name":"Other","role":"unpublished"}]' -- refresh --theme 333 || rc=$?
RC23B="$rc"
if [ "$rc" -eq 1 ] && grep -q '^error=theme_not_found theme=333 store=acme-dev' "$O" \
   && grep -q 'create --name' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P23b-absent-id-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# P23c: the same id through `pin` — one refusal, one exit code, whichever branch raises it
rc=0; L="$TMP/cpt23c"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":222,"name":"Other","role":"unpublished"}]' -- pin --theme 333 || rc=$?
if [ "$rc" -eq "$RC23B" ] && grep -q '^error=theme_not_found theme=333 store=acme-dev' "$O"; then ok
else bad P23c-pin-exit-parity "pin rc=$rc refresh rc=$RC23B out=$(head -c 160 "$O" | tr '\n' ' ')"; fi
# P23d: --allow-unverified answers a listing that gave no ANSWER, never one that answered and does
# not carry the id — a deleted theme is not a verification problem, so the flag is not a lift
rc=0; L="$TMP/cpt23d"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":222,"name":"Other","role":"unpublished"}]' \
  -- refresh --theme 333 --no-build --allow-unverified || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=theme_not_found theme=333' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P23d-allow-unverified-no-lift "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# P23e (fail-open): a listing that PARSES but names no theme is an outage, not a store with no
# themes (P11e) — absence means nothing there, so the recorded session theme still refreshes and
# the id is never called not-found. The one gate that separates the two is THEME_LIST_SILENT.
mkdir -p "$CPTD/repo/.claude/tasks/ABC-2"
printf -- '- 2026-09-13 session-theme: 777 ([ABC-2] Kever) https://acme-dev.myshopify.com/?preview_theme_id=777\n' \
  > "$CPTD/repo/.claude/tasks/ABC-2/notes.md"
rc=0; L="$TMP/cpt23e"; : > "$L"
run_cpt "$L" FAKE_LIST='[]' -- refresh --theme 777 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=777$' "$O" && ! grep -q 'theme_not_found' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P23e-empty-listing-not-a-deletion "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# …and a listing the CLI never gave at all is the refresh_unverifiable path, untouched
rc=0; L="$TMP/cpt23f"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- refresh --theme 777 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=777$' "$O" && ! grep -q 'theme_not_found' "$O"; then ok
else bad P23f-outage-not-a-deletion "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
rm -rf "$CPTD/repo/.claude"

# P23g (bug): the refusal above is refresh's only unliftable one, so it may not fire on a listing
# whose ids it cannot read. `theme list --json` also spells ids as gids (P17b/P41b are the shapes
# this store really produces), and an exact string compare answers "not on the store" for every one
# of them — turning the routine refresh into a dead end whose own hint (`create --reuse`) then dies
# on `unusable_theme_id`. The id is matched on its numeric tail instead.
GIDL='[{"id":"gid://shopify/OnlineStoreTheme/111","name":"[DEV] Kever","role":"development"},{"id":"gid://shopify/OnlineStoreTheme/555","name":"[ABC-1] Kever","role":"unpublished"},{"id":"gid://shopify/OnlineStoreTheme/999","name":"Live Theme","role":"live"}]'
rc=0; L="$TMP/cpt23g"; : > "$L"
run_cpt "$L" FAKE_LIST="$GIDL" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && ! grep -q 'theme_not_found' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P23g-gid-listing-refreshes "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# …and the same dialect still catches a deletion: tolerance is in the compare, not in the gate
rc=0; L="$TMP/cpt23h"; : > "$L"
run_cpt "$L" FAKE_LIST="$GIDL" -- refresh --theme 333 --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=theme_not_found theme=333 store=acme-dev' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P23h-gid-listing-absent-id "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# …and the live-theme guard reads that dialect too — it used to clear the PUBLISHED theme, because
# the role lookup compares the same id and a gid listing answered it with an empty role
rc=0; L="$TMP/cpt23i"; : > "$L"
run_cpt "$L" FAKE_LIST="$GIDL" -- refresh --theme 999 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=live_theme_write_refused theme=999 role=live' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P23i-gid-listing-live-guard "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# P23j (fail-open): a listing that parses and carries `id` keys the compare can make nothing of
# (no numeric tail on any of them) is a dialect this script does not speak — absence there is not a
# deletion, so the push goes ahead exactly as it did before the refusal existed
rc=0; L="$TMP/cpt23j"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":null,"name":"X","role":"unpublished"}]' -- refresh --theme 333 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=333$' "$O" && ! grep -q 'theme_not_found' "$O"; then ok
else bad P23j-unreadable-id-dialect "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# P23k: `pin` shares the matcher, so the gid listing vets there too — it used to refuse every id on
# such a store and a pin is the one refusal that leaves the developer no working command at all
FGP="$CPTD/toml/pin-gid-listing.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FGP"
rc=0; L="$TMP/cpt23k"; : > "$L"
run_cpt "$L" TOML_PATH="$FGP" FAKE_LIST="$GIDL" -- pin --theme 555 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && grep -q '^pin=rewritten$' "$O" \
   && grep -qx 'theme = "555"' "$FGP"; then ok
else bad P23k-pin-gid-listing "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FGP" | tr '\n' ';')"; fi

# P61 (bug): the OVERLAY SOURCE is as deletable as the target, and nothing vetted it — the code
# push does not use the toml's `theme =`, so a deleted dev theme let the push land and only the
# background settings pull fail (error=overlay_pull_failed + mixed_state=…, a theme carrying this
# branch's code over the settings it already had). Same evidence bar as theme_not_found, before
# the build: nothing built, nothing pushed, nothing pulled.
DEVLESS='[{"id":555,"name":"PREVIEW-X","role":"unpublished"},{"id":999,"name":"Live Theme","role":"live"}]'
for cmd in "create --name PREVIEW-X --reuse" "create --name PREVIEW-FRESH"; do
  rc=0; L="$TMP/cpt61"; : > "$L"
  run_cpt "$L" FAKE_LIST="$DEVLESS" -- $cmd || rc=$?
  if [ "$rc" -eq 1 ] \
     && grep -q '^error=dev_theme_not_found dev_theme=111 store=acme-dev — the theme pinned in ' "$O" \
     && grep -q 'pin an existing theme with `pin --theme <ID>` or fix the toml$' "$O" \
     && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ] && [ "$(cpt_calls 'theme pull' "$L")" -eq 0 ] \
     && ! grep -q '^npm=' "$L"; then ok
  else bad "P61-dev-theme-not-found[$cmd]" "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') log=$(grep -v token "$L" | tr '\n' ';')"; fi
done
# P61b: a listing that DOES carry it is the unchanged path — the run goes all the way through
rc=0; L="$TMP/cpt61b"; : > "$L"
run_cpt "$L" FAKE_LIST="[{\"id\":111,\"name\":\"[DEV] Kever\",\"role\":\"development\"},{\"id\":555,\"name\":\"PREVIEW-X\",\"role\":\"unpublished\"}]" \
  -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && ! grep -q 'dev_theme_not_found' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P61b-dev-theme-listed "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# P61c (fail-open): every shape of "the listing said nothing about ids" leaves absence meaningless,
# exactly as it does for theme_not_found — a silent call, output that is not JSON, a parseable
# listing naming no theme, and one whose ids carry no numeric tail. The run proceeds to its usual
# outcome and overlay_pull_failed stays the backstop.
i=0
for lst in "FAIL" "<html>503 Service Unavailable</html>" "[]" '[{"id":null,"name":"X","role":"unpublished"}]'; do
  i=$((i + 1)); rc=0; L="$TMP/cpt61c$i"; : > "$L"
  if [ "$lst" = FAIL ]; then run_cpt "$L" FAKE_LIST_FAIL=1 -- create --name "PREVIEW-FO$i" --no-build || rc=$?
  else run_cpt "$L" FAKE_LIST="$lst" -- create --name "PREVIEW-FO$i" --no-build || rc=$?; fi
  if ! grep -q 'dev_theme_not_found' "$O" && [ "$(cpt_calls 'theme push' "$L")" -ge 1 ]; then ok
  else bad "P61c-fail-open[$i]" "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
done
# P61d: refresh pushes code only, so the overlay source is none of its business: a deleted dev theme,
# a toml with no `theme =` line and a malformed one all let it push
F61="$CPTD/toml/no-dev-theme.toml"
printf '[environments.development]\nstore = "acme-dev"\npassword = "shptka_fixture1234"\n' > "$F61"
i=0
for t in "" "TOML_PATH=$F61" "TOML_PATH=$CPTD/toml/badid.toml"; do
  i=$((i + 1)); rc=0; L="$TMP/cpt61d$i"; : > "$L"
  run_cpt "$L" $t FAKE_LIST="$DEVLESS" -- refresh --theme 555 --no-build || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && ! grep -q '^error=' "$O" \
     && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
  else bad "P61d-refresh-needs-no-dev-theme[$i]" "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
done
# P61e: create still refuses a toml with no `theme =` line before any store call
rc=0; L="$TMP/cpt61e"; : > "$L"
run_cpt "$L" TOML_PATH="$F61" FAKE_LIST="$DEVLESS" -- create --name PREVIEW-X --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=no uncommented ' "$O" && [ ! -s "$L" ]; then ok
else bad P61e-create-needs-dev-theme "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# ------------------------------ create-preview-theme.sh build_dirtied + pushed= --
# A git checkout of the fixture: the build may rewrite a tracked file, and HEAD is the pushed commit.
CPTG="$TMP/cptgit"; cp -R "$CPTD/repo" "$CPTG"
cat > "$CPTG/package.json" <<'EOF'
{ "private": true, "scripts": { "build": "true", "dirty": "echo 'y{}' > assets/app.css", "dirtyu": "echo y > assets/é.js",
  "dirtyign": "echo '{\"b\":2}' > assets/.multi-brand-copied.json && echo 'y{}' > assets/app.css",
  "hashcss": "rm -f assets/index.*.min.css && echo 'z{}' > assets/index.b7c9e1f2.min.css && echo 'z{}' > assets/theme.min.css" } }
EOF
cpt_git() { git -C "$CPTG" -c user.name=sim -c user.email=sim@example.com "$@"; }
cpt_git init -q; cpt_git add -A; cpt_git commit -q -m init
CPTG_SHA="$(cpt_git rev-parse HEAD)"

# P70: a build that rewrites a tracked file is named in one warn line on an exit-0 run (the theme is
# still pushed); a file the developer had already modified before the build is not the build's doing,
# but it rode along in the push, so no pushed= claims the theme carries HEAD
echo '<!-- wip -->' >> "$CPTG/sections/main-product.liquid"
rc=0; L="$TMP/cpt70"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-DIRTY" --build-script dirty || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^warn=build_dirtied=assets/app.css — ' "$O" \
   && ! grep -q '^pushed=' "$O" && [ "$(cpt_calls 'theme push' "$L")" -ge 1 ]; then ok
else bad P70-build-dirtied-warn "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
cpt_git checkout -q -- .

# P70b: a clean build prints no build_dirtied line; refresh reports pushed= too
rc=0; L="$TMP/cpt70b"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=yes$' "$O" && ! grep -q 'build_dirtied' "$O" \
   && grep -q "^pushed=$CPTG_SHA$" "$O"; then ok
else bad P70b-clean-build-refresh-pushed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P70c: --no-build runs no build, so nothing can be dirtied by one; a clean create reports pushed=
rc=0; L="$TMP/cpt70c"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-NB" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=skipped$' "$O" && ! grep -q 'build_dirtied' "$O" \
   && grep -q "^pushed=$CPTG_SHA$" "$O"; then ok
else bad P70c-no-build-no-dirtied "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P70d: an untracked theme file (pushed as it stands) or a tracked build input edited but not
# committed both withhold pushed=
echo '<p>wip</p>' > "$CPTG/sections/wip.liquid"
rc=0; L="$TMP/cpt70d"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && ! grep -q '^pushed=' "$O"; then ok
else bad P70d-untracked-theme-file-no-pushed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rm -f "$CPTG/sections/wip.liquid"
printf '\n' >> "$CPTG/package.json"
rc=0; L="$TMP/cpt70e"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=yes$' "$O" && ! grep -q '^pushed=' "$O"; then ok
else bad P70e-uncommitted-build-input-no-pushed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# P70g: --no-build pushes what an earlier build made, so a dirty tracked build input outside the theme
# dirs withholds pushed= too
rc=0; L="$TMP/cpt70g"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=skipped$' "$O" && ! grep -q '^pushed=' "$O"; then ok
else bad P70g-no-build-dirty-input-no-pushed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
cpt_git checkout -q -- .
# P70f: a non-ASCII artifact is named verbatim, not C-quoted, so the notes.md line built from it
# matches base's `git -c core.quotePath=false ls-files` path
echo 'x' > "$CPTG/assets/é.js"; cpt_git add -A; cpt_git commit -q -m utf8
rc=0; L="$TMP/cpt70f"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- create --name "PREVIEW-UTF8" --build-script dirtyu || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^warn=build_dirtied=assets/é.js — ' "$O"; then ok
else bad P70f-build-dirtied-non-ascii "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
cpt_git checkout -q -- .
# P70h: a tracked file the build dirtied that .gitignore ALSO matches is the repo's accident: restored
# to HEAD after the push tree is assembled (the theme still gets the build's copy) and named in
# restored=; a dirtied file .gitignore does not match keeps warn=build_dirtied
printf 'assets/.multi-brand-copied.json\nassets/index.*.min.css\n' > "$CPTG/.gitignore"
echo '{"b":1}' > "$CPTG/assets/.multi-brand-copied.json"
cpt_git add .gitignore; cpt_git add -f assets/.multi-brand-copied.json; cpt_git commit -q -m ignored-but-tracked
rc=0; L="$TMP/cpt70h"; : > "$L"; SAVE70h="$TMP/cpt70h-push"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 CPT_PUSH_PATH_SAVE="$SAVE70h" -- refresh --theme 555 --build-script dirtyign || rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'restored=assets/.multi-brand-copied.json' "$O" \
   && grep -q '^warn=build_dirtied=assets/app.css — ' "$O" \
   && [ -z "$(cpt_git status --porcelain -- assets/.multi-brand-copied.json)" ] \
   && grep -q '"b":2' "$SAVE70h/assets/.multi-brand-copied.json"; then ok
else bad P70h-ignored-dirt-restored "rc=$rc out=$(tr '\n' ';' < "$O") status=$(cpt_git status --porcelain | tr '\n' ';')"; fi
cpt_git checkout -q -- .
# P70i: a refresh whose build wrote a content-hashed stylesheet names it, so a preview still serving
# the old index.*.min.css can be told apart; an unhashed one is not named, and a clean build prints no css=
echo 'old{}' > "$CPTG/assets/index.0aa11bb2.min.css"
rc=0; L="$TMP/cpt70i"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 --build-script hashcss || rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'css=index.b7c9e1f2.min.css' "$O" && ! grep -q '^restored=' "$O"; then ok
else bad P70i-refresh-names-hashed-css "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt70i2"; : > "$L"
run_cpt_at "$CPTG" "$CPTD/shim:$PATH" "$L" NO=1 -- refresh --theme 555 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^built=yes$' "$O" && ! grep -q '^css=' "$O"; then ok
else bad P70i2-clean-build-no-css "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rm -f "$CPTG/assets/"index.*.min.css "$CPTG/assets/theme.min.css"; cpt_git checkout -q -- .

# ------------------------------ create-preview-theme.sh shared dev theme guard --
# P54 (bug): `refresh --theme <the toml's theme id>` overwrote the SHARED dev theme's code — the id
# the toml names as the settings source is never a push target unless a workspace records it as
# this stream's session theme. Refused before the build, nothing pushed.
rc=0; L="$TMP/cpt54"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 111 || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=111 name=\[DEV\] Kever' "$O" \
   && grep -q '^hint=.*session-theme: 111' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ] && ! grep -q '^npm=' "$L"; then ok
else bad P54-dev-theme-refresh-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# P54b (bug): the name path — `--reuse` resolving to the dev theme's own name pushed code onto it
# and then overlaid its settings onto itself
rc=0; L="$TMP/cpt54b"; : > "$L"
run_cpt "$L" NO=1 -- create --name "[DEV] Kever" --reuse --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=111 name=\[DEV\] Kever' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P54b-dev-theme-reuse-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P54c: --allow-dev-theme is the one opt-out — a deliberate overwrite of the shared theme
rc=0; L="$TMP/cpt54c"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 111 --no-build --allow-dev-theme || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=111$' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad P54c-dev-theme-allow-flag "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P54c2 (blocker): --allow-unverified clears the listing-outage refusal ONLY — the dev-theme guard
# reads the toml, not the store, so an outage plus that flag must still refuse the shared theme
rc=0; L="$TMP/cpt54c2"; : > "$L"
run_cpt "$L" FAKE_LIST_FAIL=1 -- refresh --theme 111 --no-build --allow-unverified || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=111' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P54c2-dev-theme-not-cleared-by-allow-unverified "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P54c3: `pin` takes neither flag — it pushes nothing, so there is nothing for them to override
rc=0; L="$TMP/cpt54c3"; : > "$L"
run_cpt "$L" NO=1 -- pin --theme 555 --allow-dev-theme || rc=$?
OUT54="$(cat "$O")"
rc2=0; run_cpt "$L" NO=1 -- pin --theme 555 --allow-unverified || rc2=$?
if [ "$rc" -ne 0 ] && printf '%s' "$OUT54" | grep -q 'error=unknown arg: --allow-dev-theme' \
   && [ "$rc2" -ne 0 ] && grep -q 'error=unknown arg: --allow-unverified' "$O" && [ ! -s "$L" ]; then ok
else bad P54c3-pin-rejects-flags "rc=$rc rc2=$rc2 out=$OUT54 out2=$(tr '\n' ';' < "$O")"; fi

# P54d/P54e (pin): after a pin the toml's `theme =` IS the session theme — the shared dev id moved
# onto the `# fe:superseded` marker above it. The session id refreshes; the superseded one is
# still the shared theme and still refused.
FP54="$CPTD/toml/pinned.toml"
printf '[environments.development]\nstore = "acme-dev"\n# theme = "111"   # dev theme  # fe:superseded\ntheme = "555"   # dev theme\npassword = "shptka_fixture1234"\n' > "$FP54"
rc=0; L="$TMP/cpt54d"; : > "$L"
run_cpt "$L" TOML_PATH="$FP54" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P54d-pinned-toml-session-refresh-ok "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt54e"; : > "$L"
run_cpt "$L" TOML_PATH="$FP54" -- refresh --theme 111 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=111' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P54e-pinned-toml-superseded-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P54f/P54f2 (bug): a HAND-written session id (pin reported pin=unchanged — no marker, no tag) is
# indistinguishable from the shared theme in the toml; only the workspace's `session-theme:` line
# tells them apart. Recorded → proceeds; unrecorded → refused with the record-first hint.
FH54="$CPTD/toml/hand.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "555"\npassword = "shptka_fixture1234"\n' > "$FH54"
mkdir -p "$CPTD/repo/.claude/tasks/ABC-1"
printf -- '- 2026-09-06 worktree `x` on branch `y`, dev-port: 9293\n- 2026-09-06 session-theme: 555 ([ABC-1] Kever) https://acme-dev.myshopify.com/?preview_theme_id=555\n' > "$CPTD/repo/.claude/tasks/ABC-1/notes.md"
rc=0; L="$TMP/cpt54f"; : > "$L"
run_cpt "$L" TOML_PATH="$FH54" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P54f-hand-pinned-recorded-ok "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rm -rf "$CPTD/repo/.claude"
rc=0; L="$TMP/cpt54f2"; : > "$L"
run_cpt "$L" TOML_PATH="$FH54" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=555' "$O" \
   && grep -q '^hint=.*session-theme: 555' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P54f2-hand-pinned-unrecorded-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P54g (pin): a session-owned appended line (`# fe:session-theme` tag) means the block never had a
# `theme =` of its own — there is no shared dev id in this file to protect
FG54="$CPTD/toml/tagged.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "555" # fe:session-theme\npassword = "shptka_fixture1234"\n' > "$FG54"
rc=0; L="$TMP/cpt54g"; : > "$L"
run_cpt "$L" TOML_PATH="$FG54" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P54g-tagged-line-no-dev-theme "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P54h: the tag is matched by line shape — a comment merely mentioning it does not disarm the guard
FT54="$CPTD/toml/tagcomment.toml"
printf '[environments.development]\n# see fe:session-theme in the docs\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FT54"
rc=0; L="$TMP/cpt54h"; : > "$L"
run_cpt "$L" TOML_PATH="$FT54" -- refresh --theme 111 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=111' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P54h-tag-in-comment-does-not-disarm "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P54i (bug): a multi-block toml pinned in a block OTHER than the one supplying the settings source
# — the first-marker reader guarded 333 only and left the shared dev theme 111 open. Real pin run,
# so the marker shape is the one pin_toml writes; every superseded id AND the settings source refuse.
FI54="$CPTD/toml/twoblock.toml"
printf '[environments.dev]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n\n[environments.staging]\nstore = "acme-dev"\ntheme = "333"\n' > "$FI54"
rc=0; L="$TMP/cpt54i"; : > "$L"
run_cpt "$L" TOML_PATH="$FI54" -- pin --theme 555 --env staging || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^superseded_theme_id=333$' "$O" && grep -q 'fe:superseded' "$FI54"; then ok
else bad P54i-two-block-pin-setup "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
for id in 111 333; do
  rc=0; L="$TMP/cpt54i$id"; : > "$L"
  run_cpt "$L" TOML_PATH="$FI54" -- refresh --theme "$id" --no-build || rc=$?
  if [ "$rc" -ne 0 ] && grep -q "^error=dev_theme_write_refused theme=$id" "$O" \
     && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
  else bad "P54i-two-block-refused-$id" "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
done
rc=0; L="$TMP/cpt54i555"; : > "$L"
run_cpt "$L" TOML_PATH="$FI54" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P54i-two-block-session-ok "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P54j (bug): the tagged branch — a theme-less dev block gets `theme = "555" # fe:session-theme`
# appended while the settings source (777) comes from another block; the tag disarmed the guard
FJ54="$CPTD/toml/prodfirst.toml"
printf '[environments.production]\nstore = "acme-dev"\ntheme = "777"\n\n[environments.dev]\nstore = "acme-dev"\npassword = "shptka_fixture1234"\n' > "$FJ54"
rc=0; L="$TMP/cpt54j"; : > "$L"
run_cpt "$L" TOML_PATH="$FJ54" -- pin --theme 555 || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'theme = "555" # fe:session-theme' "$FJ54"; then ok
else bad P54j-tagged-pin-setup "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt54j777"; : > "$L"
run_cpt "$L" TOML_PATH="$FJ54" -- refresh --theme 777 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=777' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P54j-tagged-other-block-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt54j555"; : > "$L"
run_cpt "$L" TOML_PATH="$FJ54" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P54j-tagged-session-ok "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P54k: a COMMENTED tagged line (a pin dupe commented out) is not the settings source's tag —
# same uncommented-only test as pin_toml's own `tagged`
FK54="$CPTD/toml/tagcommented.toml"
printf '[environments.development]\nstore = "acme-dev"\n# theme = "555" # fe:session-theme\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FK54"
rc=0; L="$TMP/cpt54k"; : > "$L"
run_cpt "$L" TOML_PATH="$FK54" -- refresh --theme 111 --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=dev_theme_write_refused theme=111' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P54k-commented-tag-does-not-disarm "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P54l: a marker whose value is a NAME still marks the block as pinned — the line below it is the
# session theme, not a fallback to "the settings source is the dev theme"
FL54="$CPTD/toml/namemarker.toml"
printf '[environments.development]\nstore = "acme-dev"\n# theme = "Kever Dev"  # fe:superseded\ntheme = "555"\npassword = "shptka_fixture1234"\n' > "$FL54"
rc=0; L="$TMP/cpt54l"; : > "$L"
run_cpt "$L" TOML_PATH="$FL54" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O"; then ok
else bad P54l-name-marker-session-ok "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P58: a leading zero would clear every string-compared guard (listing, dev theme, notes) and still
# reach `theme push --theme 0111` — refused before the CLI is called, on refresh and pin alike
rc=0; L="$TMP/cpt58"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 0111 --no-build || rc=$?
OUT58="$(cat "$O")"
rc2=0; run_cpt "$L" NO=1 -- pin --theme 0111 || rc2=$?
if [ "$rc" -ne 0 ] && [ "$rc2" -ne 0 ] && printf '%s' "$OUT58" | grep -q "^error=invalid_theme_id theme='0111'" \
   && grep -q "^error=invalid_theme_id theme='0111'" "$O" && [ ! -s "$L" ]; then ok
else bad P58-leading-zero-id-refused "rc=$rc rc2=$rc2 out=$(head -c 200 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# ------------------------------ create-preview-theme.sh throttle retry + orphan reap --
# Shopify rate-limits per store+token (a running `shopify theme dev` draws on the SAME budget), so
# a bulk push can land `Throttled` while every other call is healthy — seen live on a real store
# 2026-07-26, twice, at 0% upload. FE_CPT_THROTTLE_WAITS="0 0" makes the retry pauses instant.

# P24 (bug): a code push that throttles twice then clears must succeed via the retry loop —
# without it the run dies on the FIRST 429 and (on create) orphans the server-side theme
rc=0; L="$TMP/cpt24"; : > "$L"; CNT="$TMP/cpt24.count"; rm -f "$CNT"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="0 0" FAKE_PUSH_THROTTLE_N=2 FAKE_PUSH_COUNT="$CNT" \
  -- create --name "PREVIEW-T" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" \
   && [ "$(grep -c 'argv=theme push.*--unpublished' "$L")" -eq 3 ]; then ok
else bad P24-throttle-retry-succeeds "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') pushes=$(grep -c 'argv=theme push' "$L")"; fi

# P25 (bug): a throttle that HOLDS through the retries, after the CLI already created the theme
# server-side (`--unpublished` creates first, uploads second) — the run must name the throttle as
# the cause, find the theme it created (fresh list vs the pre-push snapshot) and delete it, or a
# slot burns toward the 20/100 cap with no `created_theme=` line
rc=0; L="$TMP/cpt25"; : > "$L"; MK="$TMP/cpt25.mark"; rm -f "$MK"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="0" FAKE_PUSH_CODE_FAIL='│  Throttled' FAKE_LIST_MARK="$MK" \
  FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"}]' \
  FAKE_LIST2='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"},{"id":777,"name":"PREVIEW-T","role":"unpublished"}]' \
  -- create --name "PREVIEW-T" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=push_code_failed' "$O" && grep -q 'cause=throttled' "$O" \
   && grep -q '^created_theme=777$' "$O" && grep -q '^created_theme_deleted=yes$' "$O" \
   && grep -q 'argv=theme delete.*777' "$L"; then ok
else bad P25-throttled-orphan-reaped "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P25b (pin): only the id that APPEARED across the push is this run's — a pre-existing theme wearing
# the same name is never deleted (Shopify allows duplicate names)
rc=0; L="$TMP/cpt25b"; : > "$L"; MK="$TMP/cpt25b.mark"; rm -f "$MK"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="0" FAKE_PUSH_CODE_FAIL='│  Throttled' FAKE_LIST_MARK="$MK" \
  FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":600,"name":"PREVIEW-T","role":"unpublished"}]' \
  FAKE_LIST2='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":600,"name":"PREVIEW-T","role":"unpublished"},{"id":777,"name":"PREVIEW-T","role":"unpublished"}]' \
  -- create --name "PREVIEW-T" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^created_theme=777$' "$O" \
   && grep -q 'argv=theme delete.*777' "$L" && ! grep -q 'argv=theme delete.*600' "$L"; then ok
else bad P25b-preexisting-name-kept "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P25c (bug): attribution is "appeared ACROSS THE PUSH", and the snapshot is only worth that if it
# is taken across the push. The overlay-source check now loads the listing before the build, so a
# cached snapshot would be minutes stale — old enough for a parallel run to have created a theme
# wearing this name, which would then read as this run's orphan and be hard-deleted.
rc=0; L="$TMP/cpt25c"; : > "$L"; MK="$TMP/cpt25c.mark"; rm -f "$MK"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="" FAKE_PUSH_CODE_FAIL='Error: socket hang up' FAKE_LIST_MARK="$MK" \
  FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"}]' \
  FAKE_LIST2='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"},{"id":777,"name":"PREVIEW-T","role":"unpublished"}]' \
  -- create --name "PREVIEW-T" --build-script dropmark || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=push_code_failed' "$O" && ! grep -q '^created_theme' "$O" \
   && ! grep -q 'argv=theme delete' "$L"; then ok
else bad P25c-concurrent-theme-kept "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P26 (pin): a throttle that fired BEFORE the server-side create (no new id in the fresh list) must
# not invent a `created_theme=` claim or delete anything
rc=0; L="$TMP/cpt26"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="0" FAKE_PUSH_CODE_FAIL='│  Throttled' \
  -- create --name "PREVIEW-T" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=push_code_failed' "$O" && grep -q 'cause=throttled' "$O" \
   && ! grep -q 'created_theme=' "$O" && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad P26-no-create-no-reap "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P27 (bug): the overlay push throttling through its retries reports cause=throttled (the actionable
# hint), not the box-drawing frame line the generic `error|fail` grep fishes out of the CLI's output
rc=0; L="$TMP/cpt27"; : > "$L"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="0" FAKE_PUSH_ONLY_FAIL='│  Throttled' \
  -- create --name "PREVIEW-T" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=overlay_push_failed' "$O" && grep -q 'cause=throttled' "$O" \
   && grep -q '^created_theme_deleted=yes$' "$O"; then ok
else bad P27-overlay-throttle-cause "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P28 (pin): refresh shares the retry loop — one throttled 429, then success on the second attempt
rc=0; L="$TMP/cpt28"; : > "$L"; CNT="$TMP/cpt28.count"; rm -f "$CNT"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="0 0" FAKE_PUSH_THROTTLE_N=1 FAKE_PUSH_COUNT="$CNT" \
  -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 2 ]; then ok
else bad P28-refresh-throttle-retry "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# ------------------------------ create-preview-theme.sh overlay read-back (silent drop) --
# Shopify can reject an overlaid *.json server-side while `theme push` exits 0 with a CLEAN
# stderr — observed live on a real store 2026-08-31: a dev-theme templates/product.json carrying
# a block type absent from the branch's schemas never landed and every PDP on the "successful"
# preview 404'd. The stderr-worded drift greps (P18) cannot see this class; only a read-back can.

# P53 (bug): the drop is DETECTED — create still exits 0 (everything else landed; recovery is
# per-file via theme-json.sh set, and deleting the theme would replay the same drop), but
# overlay=partial + a warn= line naming the file and the alien type replace the silent success
rc=0; L="$TMP/cpt53"; : > "$L"
run_cpt "$L" FE_CPT_OVERLAY_VERIFY_WAIT=0 FAKE_PULL_TPL=1 FAKE_VERIFY_DROP="templates/product.json" \
  -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^overlay=partial$' "$O" \
   && grep -q '^warn=overlay_file_dropped file=templates/product.json unknown_types=delivery_banner$' "$O" \
   && grep -q '^theme_id=222$' "$O" && grep -q '^hint=' "$O" \
   && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad P53-silent-drop-detected "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P53b (pin): a clean overlay verifies — the read-back pull runs against the NEW theme and the
# happy path gains overlay=verified with no warn
rc=0; L="$TMP/cpt53b"; : > "$L"
run_cpt "$L" FAKE_PULL_TPL=1 -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^overlay=verified$' "$O" && ! grep -q 'warn=overlay' "$O" \
   && grep -q 'argv=theme pull --store acme-dev --theme 222 ' "$L"; then ok
else bad P53b-clean-overlay-verified "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P53c (pin): a file that shows up on the RE-pull was consistency lag, not a rejection — no warn
rc=0; L="$TMP/cpt53c"; : > "$L"; MK="$TMP/cpt53c.mark"; rm -f "$MK"
run_cpt "$L" FE_CPT_OVERLAY_VERIFY_WAIT=0 FAKE_PULL_TPL=1 FAKE_VERIFY_DROP="templates/product.json" \
  FAKE_VERIFY_DROP_ONCE="$MK" -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^overlay=verified$' "$O" && ! grep -q 'warn=overlay' "$O"; then ok
else bad P53c-lag-not-a-drop "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P53d (pin): the read-back pull FAILING is unverified — never a drop claim, and never a failed
# run: a verify outage must not fail a run whose pushes all succeeded
rc=0; L="$TMP/cpt53d"; : > "$L"
run_cpt "$L" FAKE_PULL_TPL=1 FAKE_PULL_FAIL_NONDEV=1 -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^overlay=unverified$' "$O" && grep -q '^warn=overlay_unverified' "$O" \
   && ! grep -q 'overlay_file_dropped' "$O" && grep -q '^theme_id=222$' "$O"; then ok
else bad P53d-verify-outage-nonfatal "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P53e (pin): FE_CPT_OVERLAY_VERIFY=0 skips — no read-back pull at all, overlay=skipped
rc=0; L="$TMP/cpt53e"; : > "$L"
run_cpt "$L" FE_CPT_OVERLAY_VERIFY=0 FAKE_PULL_TPL=1 FAKE_VERIFY_DROP="templates/product.json" \
  -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^overlay=skipped$' "$O" && ! grep -q 'warn=overlay' "$O" \
   && [ "$(cpt_calls 'theme pull' "$L")" -eq 1 ]; then ok
else bad P53e-verify-kill-switch "rc=$rc out=$(tr '\n' ';' < "$O") pulls=$(cpt_calls 'theme pull' "$L")"; fi

# P53f (bug): the REAL input shape — Shopify stamps a /*…*/ banner onto every *.json it serves, so
# a jq that is handed the file as-is always fails and the type read silently degrades to the raw
# grep. Banner stripped, the same drop still names exactly the one alien type.
rc=0; L="$TMP/cpt53f"; : > "$L"
run_cpt "$L" FE_CPT_OVERLAY_VERIFY_WAIT=0 FAKE_PULL_BANNER=1 FAKE_PULL_TPL=1 \
  FAKE_VERIFY_DROP="templates/product.json" -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^overlay=partial$' "$O" \
   && grep -q '^warn=overlay_file_dropped file=templates/product.json unknown_types=delivery_banner$' "$O"; then ok
else bad P53f-banner-still-typed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P53g (bug): a malformed wait falls back to the default instead of handing `sleep` an argument it
# refuses — under `set -e` that aborted the run AFTER the theme existed, so stdout carried neither
# the id nor an error=. `1.2.3` passes a bytes-only filter, which is why it is the fixture here;
# this is the one row in the section that pays the fallback pause.
rc=0; L="$TMP/cpt53g"; : > "$L"
run_cpt "$L" FE_CPT_OVERLAY_VERIFY_WAIT=1.2.3 FAKE_PULL_TPL=1 \
  FAKE_VERIFY_DROP="templates/product.json" -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^overlay=partial$' "$O"; then ok
else bad P53g-malformed-wait "rc=$rc out=$(tr '\n' ';' < "$O") err=$(head -c 200 "$E" | tr '\n' ' ')"; fi

# P53h (pin): a dropped file with no section/block types to name gets the BARE warn line —
# unknown_types= is omitted, never printed empty, so a reader is not told to hunt a phantom type
rc=0; L="$TMP/cpt53h"; : > "$L"
run_cpt "$L" FE_CPT_OVERLAY_VERIFY_WAIT=0 FAKE_VERIFY_DROP="config/settings_data.json" \
  -- create --name "PREVIEW-V" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^overlay=partial$' "$O" \
   && grep -q '^warn=overlay_file_dropped file=config/settings_data.json$' "$O"; then ok
else bad P53h-bare-warn "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P53i (bug): the read-back runs on the --reuse path too — the drop is likeliest there, and a
# reused theme must still not be deleted over a warning
rc=0; L="$TMP/cpt53i"; : > "$L"
run_cpt "$L" FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":555,"name":"PREVIEW-V","role":"unpublished"}]' \
  FE_CPT_OVERLAY_VERIFY_WAIT=0 FAKE_PULL_TPL=1 FAKE_VERIFY_DROP="templates/product.json" \
  -- create --name "PREVIEW-V" --reuse --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && grep -q '^reused=true$' "$O" \
   && grep -q '^overlay=partial$' "$O" \
   && grep -q '^warn=overlay_file_dropped file=templates/product.json unknown_types=delivery_banner$' "$O" \
   && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad P53i-reuse-verified "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P55 (bug): a dev-theme pull that exits 0 with NO settings file used to push nothing and read
# back as "nothing missing" — overlay=verified on a preview carrying default settings. On a fresh
# create that is a failed overlay: the code-only theme is deleted and named, like any pull failure
rc=0; L="$TMP/cpt55"; : > "$L"
run_cpt "$L" FAKE_PULL_EMPTY=1 -- create --name "PREVIEW-E" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=overlay_pull_failed$' "$O" \
   && grep -q '^cause=.*0 \*\.json' "$O" && grep -q '^created_theme=222$' "$O" \
   && grep -q '^created_theme_deleted=yes$' "$O" && ! grep -q '^overlay=' "$O" \
   && [ "$(grep -c 'argv=theme push.*--only' "$L")" -eq 0 ] \
   && [ "$(grep -c 'argv=theme delete --store acme-dev --theme 222 --force' "$L")" -eq 1 ]; then ok
else bad P55-overlay-empty-create "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P55b (bug): on --reuse deletion is off the table — the theme keeps its previous settings, and
# the run says so as overlay=empty + warn=overlay_empty instead of a vacuous verified
rc=0; L="$TMP/cpt55b"; : > "$L"
run_cpt "$L" FAKE_PULL_EMPTY=1 -- create --name "[ABC-1] Kever" --reuse --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && grep -q '^reused=true$' "$O" \
   && grep -q '^overlay=empty$' "$O" && grep -q '^warn=overlay_empty dev_theme_id=111 ' "$O" \
   && ! grep -q 'overlay_file_dropped\|overlay_unverified' "$O" \
   && [ "$(grep -c 'argv=theme push.*--only' "$L")" -eq 0 ] \
   && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad P55b-overlay-empty-reuse "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi

# P56: the repo's .shopifyignore rides along into the pushed code dir MINUS its locale lines — a
# `locales/*.json` exclude (plus its `!` negations) would leave a fresh preview with no locale
# files at all; every other exclude stays. The fixture file is removed afterwards: every later
# cpt case shares this repo.
printf 'locales/*.json\n!locales/en.default.json\nconfig/settings_data.json\n' > "$CPTD/repo/.shopifyignore"
rc=0; L="$TMP/cpt56"; : > "$L"; SAVE56="$TMP/cpt56.push"; rm -rf "$SAVE56"
run_cpt "$L" CPT_PUSH_PATH_SAVE="$SAVE56" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && [ -f "$SAVE56/assets/app.css" ] \
   && [ "$(cat "$SAVE56/.shopifyignore")" = 'config/settings_data.json' ] \
   && [ "$(cat "$CPTD/repo/.shopifyignore")" = "$(printf 'locales/*.json\n!locales/en.default.json\nconfig/settings_data.json')" ]; then ok
else bad P56-shopifyignore-locales-stripped "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') pushed=$(cat "$SAVE56/.shopifyignore" 2>&1 | tr '\n' ';')"; fi
rm -f "$CPTD/repo/.shopifyignore"
# P56b: no .shopifyignore in the repo → none is invented in the pushed dir
rc=0; L="$TMP/cpt56b"; : > "$L"; SAVE56B="$TMP/cpt56b.push"; rm -rf "$SAVE56B"
run_cpt "$L" CPT_PUSH_PATH_SAVE="$SAVE56B" -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$SAVE56B/assets/app.css" ] && [ ! -e "$SAVE56B/.shopifyignore" ]; then ok
else bad P56b-no-shopifyignore "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') ls=$(ls -a "$SAVE56B" 2>&1 | tr '\n' ' ')"; fi

# P57: the cleanup delete itself failing is reported as created_theme_deleted=failed — the reader
# acts on that value (the theme is still burning a slot), so it must never read `yes` or vanish.
# Both producers: the overlay failure path on a fresh create (P4 shape) …
rc=0; L="$TMP/cpt57"; : > "$L"
run_cpt "$L" FAKE_PULL_FAIL=1 FAKE_DELETE_FAIL=1 -- create --name "PREVIEW-Z" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=overlay_pull_failed' "$O" \
   && grep -q '^created_theme=222$' "$O" && grep -q '^created_theme_deleted=failed$' "$O" \
   && [ "$(cpt_calls 'theme delete --store acme-dev --theme 222 --force' "$L")" -eq 1 ]; then ok
else bad P57-delete-failed-overlay "rc=$rc out=$(tr '\n' ';' < "$O") log=$(tr '\n' ';' < "$L")"; fi
# … and the throttled-create orphan reap (P25 shape)
rc=0; L="$TMP/cpt57b"; : > "$L"; MK="$TMP/cpt57b.mark"; rm -f "$MK"
run_cpt "$L" FE_CPT_THROTTLE_WAITS="0" FAKE_PUSH_CODE_FAIL='│  Throttled' FAKE_LIST_MARK="$MK" FAKE_DELETE_FAIL=1 \
  FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"}]' \
  FAKE_LIST2='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":999,"name":"Live Theme","role":"live"},{"id":777,"name":"PREVIEW-T","role":"unpublished"}]' \
  -- create --name "PREVIEW-T" --no-build || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=push_code_failed' "$O" && grep -q 'cause=throttled' "$O" \
   && grep -q '^created_theme=777$' "$O" && grep -q '^created_theme_deleted=failed$' "$O" \
   && [ "$(cpt_calls 'theme delete --store acme-dev --theme 777 --force' "$L")" -eq 1 ]; then ok
else bad P57b-delete-failed-reap "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# N1-N3: a flag given as the LAST arg with no value — each script's need_val stops before any CLI
# or runner call, on its own channel (theme-json/gql: stderr exit 2; create-preview-theme: the
# stdout error= contract, exit 1)
rc=0; L="$TMP/n1"; : > "$L"; M="$TMP/n1.marker"; rm -f "$M"
TJ_GQL_LOG="$L" TJ_CLI_MARKER="$M" PATH="$TJSHIM:$PATH" "$BASH_BIN" "$TJDIR/theme-json.sh" get --theme >"$O" 2>"$E" || rc=$?
assert N1-theme-json-need-val 2 "$rc" "$E" "error=missing_value flag=--theme"
if [ ! -s "$L" ] && [ ! -e "$M" ]; then ok; else bad N1-no-engine "an engine ran before the usage error"; fi
rc=0; L="$TMP/n2"; : > "$L"; M="$TMP/n2.marker"; rm -f "$M"
GQL_LOG="$L" CURL_MARKER="$M" run_gql --query >"$O" 2>"$E" || rc=$?
assert N2-gql-need-val 2 "$rc" "$E" "error=missing_value flag=--query"
if [ ! -s "$L" ] && [ ! -e "$M" ]; then ok; else bad N2-no-engine "an engine ran before the usage error"; fi
rc=0; L="$TMP/n3"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=missing value for --theme$' "$O" && [ ! -s "$L" ]; then ok
else bad N3-cpt-need-val "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# ------------------------------------- create-preview-theme.sh session-theme pin --
# `pin` (and `--pin-toml`) REWRITE the developer's shopify.theme.toml, so every case below gets
# its OWN copy: $CPTD/repo/shopify.theme.toml is the config every other cpt case runs against and
# a rewrite in place would silently poison the ones asserting dev_theme_id=111 (P46 proves it did
# not happen). The pinned id has to be a theme the store actually lists, so these run against a
# listing carrying 222 next to the live theme.
PIN_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":222,"name":"[ABC-1] session","role":"unpublished"},{"id":999,"name":"Live Theme","role":"live"}]'
fhash() { cksum < "$1"; }

# P29 (pin): the FIRST uncommented `theme =` line takes the session id — the VALUE only, with the
# line's spacing and trailing comment intact — and nothing is pushed. The config's own path is
# not echoed back: the caller passed it in. The file two lines down holds the Theme Access
# token: it must survive untouched and never reach the output.
F="$CPTD/toml/pin-basic.toml"
printf '# session config\n[environments.development]\nstore = "acme-dev"\ntheme = "111"   # dev theme\npassword = "shptka_fixture1234"\n' > "$F"
rc=0; L="$TMP/cpt29"; : > "$L"
run_cpt "$L" TOML_PATH="$F" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^pin=rewritten$' "$O" \
   && grep -q '^pin_env=development$' "$O" \
   && grep -q '^commented_dupes=0$' "$O" && ! grep -q '^pinned_toml=' "$O" \
   && grep -qx 'theme = "222"   # dev theme' "$F" \
   && [ "$(grep -c 'shptka_fixture1234' "$F")" -eq 1 ] && ! grep -q 'shptka' "$O" "$E" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ] && [ "$(cpt_calls 'theme pull' "$L")" -eq 0 ]; then ok
else bad P29-pin-rewrites-first "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F" | tr '\n' ';')"; fi

# P29b (bug): the id the pin REPLACED is preserved, commented and tagged, right above the pinned
# line — this file is gitignored, so overwriting the shared dev theme id in place would leave it
# recorded nowhere and a mis-pin unrecoverable without hunting it down in the Shopify admin. The
# id is reported too (`superseded_theme_id=`), so the caller can note it.
if grep -qx '# theme = "111"   # dev theme  # fe:superseded' "$F" \
   && grep -q '^superseded_theme_id=111$' "$O"; then ok
else bad P29b-pin-preserves-old-id "out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F" | tr '\n' ';')"; fi

# P30 (blocker): a multi-environment toml. `shopify theme dev -e dev` reads `[environments.dev]`,
# NOT the first block in the file — a file-order pin dropped the session id into
# `[environments.production]` (usually the LIVE theme's id, gone for good) and commented out the
# line the dev server actually resolves. The pin is block-scoped: `dev` wins, production is not
# touched at all, and only duplicates INSIDE the target block are commented out.
FM="$CPTD/toml/pin-multi.toml"
printf '[environments.production]\nstore = "acme-dev"\ntheme = "999001"\npassword = "shptka_fixture1234"\n\n[environments.dev]\nstore = "acme-dev"\n# theme = "333"\ntheme = "111"\ntheme = "444"\n' > "$FM"
rc=0; L="$TMP/cpt30"; : > "$L"
run_cpt "$L" TOML_PATH="$FM" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin=rewritten$' "$O" && grep -q '^pin_env=dev$' "$O" \
   && grep -q '^commented_dupes=1$' "$O" && grep -q '^superseded_theme_id=111$' "$O" \
   && grep -qx 'theme = "999001"' "$FM" && grep -qx 'theme = "222"' "$FM" \
   && [ "$(grep -c '^theme = ' "$FM")" -eq 2 ] \
   && grep -qx '# theme = "111"  # fe:superseded' "$FM" \
   && grep -qx '# theme = "444"' "$FM" && grep -qx '# theme = "333"' "$FM"; then ok
else bad P30-pin-scoped-to-env "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FM" | tr '\n' ';')"; fi

# P30b (blocker): several environment blocks and none named dev/development — there is no way to
# know which one the dev server reads, and guessing writes a preview id over a real environment's
# theme. Refuse by name, change nothing, and say what the escape hatch is.
FAM="$CPTD/toml/pin-ambig.toml"
printf '[environments.production]\nstore = "acme-dev"\ntheme = "999001"\npassword = "shptka_fixture1234"\n\n[environments.staging]\nstore = "acme-dev"\ntheme = "444"\n' > "$FAM"
HAM="$(fhash "$FAM")"
rc=0; L="$TMP/cpt30b"; : > "$L"
run_cpt "$L" TOML_PATH="$FAM" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=ambiguous_env' "$O" && grep -q -- '--env' "$O" \
   && [ "$(fhash "$FAM")" = "$HAM" ]; then ok
else bad P30b-pin-ambiguous-env "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P30c (blocker): …and `--env <name>` is that escape hatch — it pins the named block and only it
rc=0; L="$TMP/cpt30c"; : > "$L"
run_cpt "$L" TOML_PATH="$FAM" FAKE_LIST="$PIN_LIST" -- pin --theme 222 --env staging || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin_env=staging$' "$O" && grep -qx 'theme = "999001"' "$FAM" \
   && grep -qx 'theme = "222"' "$FAM" && grep -qx '# theme = "444"  # fe:superseded' "$FAM"; then ok
else bad P30c-pin-explicit-env "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FAM" | tr '\n' ';')"; fi

# P30d (blocker): a typo in --env must not fall back to "some other block" — nothing is written
HAM2="$(fhash "$FAM")"
rc=0; L="$TMP/cpt30d"; : > "$L"
run_cpt "$L" TOML_PATH="$FAM" FAKE_LIST="$PIN_LIST" -- pin --theme 222 --env nope || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=env_not_found' "$O" && grep -q "production staging" "$O" \
   && [ "$(fhash "$FAM")" = "$HAM2" ]; then ok
else bad P30d-pin-env-not-found "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P31 (pin): no uncommented `theme =` line at all — the id is INSERTED after the first
# uncommented `store =` (the environment block the CLI resolves), never at the top of the file
# where it would land outside every block and be ignored. The inserted line carries the
# `# fe:session-theme` tag: it is session-owned (nothing was superseded), and the tag is what
# lets worktree-theme.sh's unpin delete it and restore the original no-theme state.
FA="$CPTD/toml/pin-append.toml"
printf '[environments.development]\nstore = "acme-dev"\n# theme = "111"\npassword = "shptka_fixture1234"\n' > "$FA"
rc=0; L="$TMP/cpt31"; : > "$L"
run_cpt "$L" TOML_PATH="$FA" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
WANT31='[environments.development]
store = "acme-dev"
theme = "222" # fe:session-theme
# theme = "111"
password = "shptka_fixture1234"'
if [ "$rc" -eq 0 ] && grep -q '^pin=appended$' "$O" && grep -q '^commented_dupes=0$' "$O" \
   && ! grep -q '^superseded_theme_id=' "$O" \
   && [ "$(cat "$FA")" = "$WANT31" ]; then ok
else bad P31-pin-append "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FA" | tr '\n' ';')"; fi

# P31a (blocker): the mirror of P30 for the append path — `store =` at TOP level and the only
# `theme =` commented out inside `[environments.dev]`. Anchoring on the file's first `store =`
# inserted the line at top level, where `-e dev` never reads it: a pin that is a silent no-op for
# the dev server. The block owns the insert; the top-level anchor is not its anchor.
FAT="$CPTD/toml/pin-append-env.toml"
printf 'store = "acme-dev"\npassword = "shptka_fixture1234"\n\n[environments.dev]\n# theme = "111"\n' > "$FAT"
rc=0; L="$TMP/cpt31a"; : > "$L"
run_cpt "$L" TOML_PATH="$FAT" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
WANT31A='store = "acme-dev"
password = "shptka_fixture1234"

[environments.dev]
theme = "222" # fe:session-theme
# theme = "111"'
if [ "$rc" -eq 0 ] && grep -q '^pin=appended$' "$O" && grep -q '^pin_env=dev$' "$O" \
   && [ "$(cat "$FAT")" = "$WANT31A" ]; then ok
else bad P31a-pin-append-in-block "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FAT" | tr '\n' ';')"; fi

# P31b (bug): a config with no `theme` key ANYWHERE. The dev-theme-id guard runs before the
# subcommand dispatch, so pin — the one mode whose job is to repair that exact state — used to
# die on `no uncommented theme = line` before it ever ran.
FA2="$CPTD/toml/pin-notheme.toml"
printf '[environments.development]\nstore = "acme-dev"\npassword = "shptka_fixture1234"\n' > "$FA2"
rc=0; L="$TMP/cpt31b"; : > "$L"
run_cpt "$L" TOML_PATH="$FA2" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
WANT31B='[environments.development]
store = "acme-dev"
theme = "222" # fe:session-theme
password = "shptka_fixture1234"'
if [ "$rc" -eq 0 ] && grep -q '^pin=appended$' "$O" && [ "$(cat "$FA2")" = "$WANT31B" ]; then ok
else bad P31b-pin-no-theme-key "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FA2" | tr '\n' ';')"; fi

# P31c (bug): the same relaxation for a MALFORMED value — `invalid_dev_theme_id` is also a
# pre-dispatch hard stop, and refusing to pin over garbage leaves the developer hand-editing the
# very file the pin exists to fix
FA3="$CPTD/toml/pin-badid.toml"
printf "[environments.development]\nstore = 'acme-dev'\ntheme = 'theme = 111'\npassword = 'shptka_fixture1234'\n" > "$FA3"
rc=0; L="$TMP/cpt31c"; : > "$L"
run_cpt "$L" TOML_PATH="$FA3" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin=rewritten$' "$O" && grep -qx "theme = '222'" "$FA3"; then ok
else bad P31c-pin-repairs-bad-id "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FA3" | tr '\n' ';')"; fi

# P31d (bug): and the relaxation is scoped to `pin` — every OTHER mode still hard-stops on a
# config with no dev theme id, because the settings pull has nothing to pull from
FA4="$CPTD/toml/pin-notheme2.toml"
printf '[environments.development]\nstore = "acme-dev"\npassword = "shptka_fixture1234"\n' > "$FA4"
rc=0; L="$TMP/cpt31d"; : > "$L"
run_cpt "$L" TOML_PATH="$FA4" FAKE_LIST="$PIN_LIST" -- info || rc=$?
OUT31D="$(cat "$O")"
rc2=0; run_cpt "$L" TOML_PATH="$CPTD/toml/badid.toml" -- create --name "PREVIEW-X" --no-build || rc2=$?
if [ "$rc" -ne 0 ] && printf '%s' "$OUT31D" | grep -q 'no uncommented' \
   && [ "$rc2" -ne 0 ] && grep -q 'error=invalid_dev_theme_id' "$O"; then ok
else bad P31d-guards-kept-off-pin "rc=$rc rc2=$rc2 out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P32 (pin): re-pinning the SAME id is a byte-for-byte no-op — a skill re-entering a session
# re-pins silently, and a "changed" file there would churn the developer's git status forever.
# A no-op supersedes nothing, so `superseded_theme_id=` must not appear (not even empty-valued):
# the caller records that key as "an id went away" and would note a lie.
H32="$(fhash "$FM")"
rc=0; L="$TMP/cpt32"; : > "$L"
run_cpt "$L" TOML_PATH="$FM" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin=unchanged$' "$O" && [ "$(fhash "$FM")" = "$H32" ] \
   && ! grep -q '^superseded_theme_id=' "$O"; then ok
else bad P32-pin-idempotent "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FM" | tr '\n' ';')"; fi

# P33 (pin): re-pinning a DIFFERENT id swaps cleanly — one uncommented line per block still, the
# other environment is still untouched, and the lines pin #1 commented out stay commented (they
# are not re-commented into `# # theme`)
rc=0; L="$TMP/cpt33"; : > "$L"
run_cpt "$L" TOML_PATH="$FM" FAKE_LIST="$PIN_LIST" -- pin --theme 111 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin=rewritten$' "$O" && grep -q '^commented_dupes=0$' "$O" \
   && [ "$(grep -c '^theme = ' "$FM")" -eq 2 ] && grep -qx 'theme = "111"' "$FM" \
   && grep -qx 'theme = "999001"' "$FM" \
   && grep -qx '# theme = "444"' "$FM" && ! grep -q '# # theme' "$FM"; then ok
else bad P33-pin-repin-new-id "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FM" | tr '\n' ';')"; fi

# P33b (bug): the superseded marker records the ORIGINAL value and is never stacked — a second
# re-pin must not push the shared dev theme id out of the file behind a chain of session ids, and
# a second marker line would also cost the byte-idempotence P32 leans on
if [ "$(grep -c 'fe:superseded' "$FM")" -eq 1 ] \
   && grep -qx '# theme = "111"  # fe:superseded' "$FM"; then ok
else bad P33b-marker-not-stacked "toml=$(grep -v password "$FM" | tr '\n' ';')"; fi

# P34 (pin): a non-numeric id is refused before any CLI call — the CLI resolves a NAME to any
# theme, and a name written into the config would be re-resolved on every later run
H34="$(fhash "$FM")"
rc=0; L="$TMP/cpt34"; : > "$L"
run_cpt "$L" TOML_PATH="$FM" FAKE_LIST="$PIN_LIST" -- pin --theme "Live Theme" || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=invalid_theme_id' "$O" \
   && [ "$(grep -c 'argv=' "$L")" -eq 0 ] && [ "$(fhash "$FM")" = "$H34" ]; then ok
else bad P34-pin-name-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P35 (pin): the live-theme guard covers pin-only mode too — pinning the PUBLISHED theme would
# point `shopify theme dev` at the storefront and sync every save onto it
rc=0; L="$TMP/cpt35"; : > "$L"
run_cpt "$L" TOML_PATH="$FM" FAKE_LIST="$PIN_LIST" -- pin --theme 999 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=live_theme_write_refused' "$O" \
   && [ "$(fhash "$FM")" = "$H34" ]; then ok
else bad P35-pin-live-refused "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P36 (pin): an id absent from a READABLE listing is a typo, and pinning it would break every
# later run (settings pull, info, `theme dev`) with an error naming the config, not the typo
rc=0; L="$TMP/cpt36"; : > "$L"
run_cpt "$L" TOML_PATH="$FM" FAKE_LIST="$PIN_LIST" -- pin --theme 888 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=theme_not_found' "$O" && [ "$(fhash "$FM")" = "$H34" ]; then ok
else bad P36-pin-unknown-id "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ')"; fi

# P37 (blocker): a `theme list` that never answered leaves the id UNVERIFIABLE — and unlike a
# refresh (one push; a recorded session theme or --allow-unverified gets through, P11), a pin
# PERSISTS in the config, so fail-open would leave a typo pinned until a human notices.
# Standalone `pin` refuses and changes nothing; retry when the store answers.
FO="$CPTD/toml/pin-outage.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FO"
H37="$(fhash "$FO")"
rc=0; L="$TMP/cpt37"; : > "$L"
run_cpt "$L" TOML_PATH="$FO" FAKE_LIST_FAIL=1 -- pin --theme 888 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=theme_unverifiable' "$O" \
   && ! grep -q '^pin=' "$O" && [ "$(fhash "$FO")" = "$H37" ]; then ok
else bad P37-pin-outage-refused "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FO" | tr '\n' ';')"; fi

# P37b: create/refresh --pin-toml hold a REAL theme by pin time, so the same outage must not
# cost the caller the pin (or the id) — the pin lands, but `warn=pin_unvetted` says it was
# never checked against the store, printed BEFORE the pin keys so a caller acting on pin=
# has already seen it. (An unrecorded id needs --allow-unverified to get past
# refresh_unverifiable at all — P11.)
rc=0; L="$TMP/cpt37b"; : > "$L"
run_cpt "$L" TOML_PATH="$FO" FAKE_LIST_FAIL=1 -- refresh --theme 222 --no-build --pin-toml --allow-unverified || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^warn=pin_unvetted$' "$O" \
   && grep -q '^pin=rewritten$' "$O" && grep -qx 'theme = "222"' "$FO" \
   && [ "$(grep -n '^warn=pin_unvetted$' "$O" | cut -d: -f1)" -lt "$(grep -n '^pin=' "$O" | head -1 | cut -d: -f1)" ]; then ok
else bad P37b-pin-toml-outage-unvetted "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FO" | tr '\n' ';')"; fi

# P38 (pin): a Windows-edited config keeps its CRLF endings — a rewrite that dropped the CR on
# one line only would leave a mixed-ending file the developer's diff cannot explain
FC="$CPTD/toml/pin-crlf.toml"
printf '[environments.development]\r\nstore = "acme-dev"\r\ntheme = "111"\r\npassword = "shptka_fixture1234"\r\n' > "$FC"
rc=0; L="$TMP/cpt38"; : > "$L"
run_cpt "$L" TOML_PATH="$FC" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
CR38="$(tr -cd '\r' < "$FC" | wc -c | tr -d ' ')"; LF38="$(tr -cd '\n' < "$FC" | wc -c | tr -d ' ')"
# 5 lines now: the superseded marker the rewrite inserts carries the file's endings too
if [ "$rc" -eq 0 ] && [ "$CR38" -eq 5 ] && [ "$LF38" -eq 5 ] \
   && grep -q 'theme = "222"' "$FC" && grep -q '# theme = "111"  # fe:superseded' "$FC"; then ok
else bad P38-pin-crlf "rc=$rc cr=$CR38 lf=$LF38 out=$(tr '\n' ';' < "$O")"; fi

# P39 (pin): the quoting style is the developer's — a single-quoted value stays single-quoted,
# so a re-pin of the same id can stay a byte-for-byte no-op (P32) whatever the file looks like
FQ="$CPTD/toml/pin-quote.toml"
printf "[environments.development]\nstore = 'acme-dev'\ntheme = '111'\npassword = 'shptka_fixture1234'\n" > "$FQ"
rc=0; L="$TMP/cpt39"; : > "$L"
run_cpt "$L" TOML_PATH="$FQ" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -qx "theme = '222'" "$FQ" \
   && grep -qx "# theme = '111'  # fe:superseded" "$FQ"; then ok
else bad P39-pin-single-quote "rc=$rc toml=$(grep -v password "$FQ" | tr '\n' ';')"; fi

# P39b (pin): and a BARE value stays bare, with its trailing comment where it was
FB2="$CPTD/toml/pin-bare.toml"
printf '[environments.development]\nstore = acme-dev\ntheme = 111  # dev\npassword = "shptka_fixture1234"\n' > "$FB2"
rc=0; L="$TMP/cpt39b"; : > "$L"
run_cpt "$L" TOML_PATH="$FB2" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'theme = 222  # dev' "$FB2" \
   && grep -qx '# theme = 111  # dev  # fe:superseded' "$FB2"; then ok
else bad P39b-pin-bare "rc=$rc toml=$(grep -v password "$FB2" | tr '\n' ';')"; fi

# P40 (pin): a file whose last byte is not a newline must not gain one — that alone would make
# the next re-pin a "change" and break the idempotence the re-entry rule leans on
FN="$CPTD/toml/pin-nonl.toml"
printf '[environments.development]\nstore = "acme-dev"\npassword = "shptka_fixture1234"\ntheme = "111"' > "$FN"
rc=0; L="$TMP/cpt40"; : > "$L"
run_cpt "$L" TOML_PATH="$FN" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
H40="$(fhash "$FN")"
rc2=0; run_cpt "$L" TOML_PATH="$FN" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && grep -q '^pin=unchanged$' "$O" \
   && [ -n "$(tail -c 1 "$FN")" ] && grep -qx 'theme = "222"' "$FN" \
   && [ "$(fhash "$FN")" = "$H40" ]; then ok
else bad P40-pin-no-trailing-newline "rc=$rc rc2=$rc2 toml=$(grep -v password "$FN" | tr '\n' ';')"; fi

# P41 (pin): `create --pin-toml` end to end — the theme keys still come first (a caller that
# lost the id could not clean the theme up), then the pin keys, and the config now holds it
FCR="$CPTD/toml/pin-create.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FCR"
rc=0; L="$TMP/cpt41"; : > "$L"
run_cpt "$L" TOML_PATH="$FCR" -- create --name "PREVIEW-PIN" --no-build --pin-toml || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^pin=rewritten$' "$O" \
   && grep -qx 'theme = "222"' "$FCR" \
   && [ "$(grep -n '^theme_id=' "$O" | cut -d: -f1)" -lt "$(grep -n '^pin=' "$O" | head -1 | cut -d: -f1)" ]; then ok
else bad P41-create-pin-toml "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FCR" | tr '\n' ';')"; fi

# P41b (bug): `create --pin-toml` used to pin whatever `--json` handed back, unvetted. A
# gid-shaped id (a shape this store's listings really do use — see the unusable_theme_id case)
# written into the config bricks every later run of the script with `invalid_dev_theme_id`, in a
# gitignored file only a hand edit repairs. The id is re-vetted first, and a non-numeric one is a
# reported pin FAILURE — the run still succeeds and still prints the theme id, since the theme is
# real by then and a caller that lost it cannot clean it up.
FGID="$CPTD/toml/pin-gid.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FGID"
HGID="$(fhash "$FGID")"
rc=0; L="$TMP/cpt41b"; : > "$L"
run_cpt "$L" TOML_PATH="$FGID" \
  FAKE_PUSH_JSON='{"theme":{"id":"gid://shopify/OnlineStoreTheme/700","preview_url":"https://x","editor_url":"https://y"}}' \
  -- create --name "PREVIEW-GID" --no-build --pin-toml || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=gid://shopify/OnlineStoreTheme/700$' "$O" \
   && grep -q '^pin=failed$' "$O" && grep -q '^pin_error=.*non-numeric theme id' "$O" \
   && [ "$(fhash "$FGID")" = "$HGID" ]; then ok
else bad P41b-create-pin-rejects-gid "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FGID" | tr '\n' ';')"; fi

# P42 (pin): `refresh --pin-toml` pins the id it was pointed at, so a QA refresh of the session
# theme re-asserts the pin instead of leaving the config on whatever was there before
FRF="$CPTD/toml/pin-refresh.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FRF"
rc=0; L="$TMP/cpt42"; : > "$L"
run_cpt "$L" TOML_PATH="$FRF" FAKE_LIST="$PIN_LIST" -- refresh --theme 222 --no-build --pin-toml || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^pin=rewritten$' "$O" \
   && grep -q '^commented_dupes=0$' "$O" && grep -qx 'theme = "222"' "$FRF"; then ok
else bad P42-refresh-pin-toml "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$FRF" | tr '\n' ';')"; fi

# P48 (blocker): the appended pin line is exactly `theme = "<id>" # fe:session-theme` — and a
# same-id re-pin on the tagged line stays a byte-for-byte no-op (the tag must not break the
# idempotence P32 established for the rewrite path)
F48="$CPTD/toml/pin-tag.toml"
printf '[environments.development]\nstore = "acme-dev"\npassword = "shptka_fixture1234"\n' > "$F48"
rc=0; L="$TMP/cpt48"; : > "$L"
run_cpt "$L" TOML_PATH="$F48" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
H48="$(fhash "$F48")"
rc2=0; run_cpt "$L" TOML_PATH="$F48" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && grep -q '^pin=unchanged$' "$O" \
   && grep -qx 'theme = "222" # fe:session-theme' "$F48" \
   && ! grep -q 'fe:superseded' "$F48" && [ "$(fhash "$F48")" = "$H48" ]; then ok
else bad P48-append-session-tag "rc=$rc rc2=$rc2 out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F48" | tr '\n' ';')"; fi

# P48b (blocker): re-pinning a DIFFERENT id onto a tagged line swaps the value, KEEPS the tag and
# writes NO fe:superseded marker — the line is session-owned, the block's original state had no
# `theme =` at all, so there is nothing to supersede and unpin must still simply delete the line
rc=0; L="$TMP/cpt48b"; : > "$L"
run_cpt "$L" TOML_PATH="$F48" FAKE_LIST="$PIN_LIST" -- pin --theme 111 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin=rewritten$' "$O" \
   && grep -qx 'theme = "111" # fe:session-theme' "$F48" \
   && ! grep -q 'fe:superseded' "$F48"; then ok
else bad P48b-repin-keeps-tag-no-marker "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F48" | tr '\n' ';')"; fi

# P49 (bug): only a REAL marker line (`# theme = … # fe:superseded`) counts as "this block is
# already pinned" — a stray comment merely containing the string used to suppress the marker, so
# a real pin overwrote the dev theme id with NO commented copy left to restore
F49="$CPTD/toml/pin-stray.toml"
printf '[environments.development]\nstore = "acme-dev"\n# NB fe:superseded markers are plugin-managed\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$F49"
rc=0; L="$TMP/cpt49"; : > "$L"
run_cpt "$L" TOML_PATH="$F49" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^superseded_theme_id=111$' "$O" \
   && grep -qx '# theme = "111"  # fe:superseded' "$F49" \
   && grep -qx '# NB fe:superseded markers are plugin-managed' "$F49" \
   && grep -qx 'theme = "222"' "$F49"; then ok
else bad P49-stray-marker-comment "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F49" | tr '\n' ';')"; fi

# P50 (blocker): a SINGLE block not named dev/development is no longer auto-picked — the count
# proves nothing about which environment `shopify theme dev -e <name>` reads, and a lone
# [environments.production] usually names the LIVE theme's id. Refused without --env, nothing
# written; --env production is the explicit escape hatch.
F50="$CPTD/toml/pin-single-prod.toml"
printf '[environments.production]\nstore = "acme-dev"\ntheme = "999001"\npassword = "shptka_fixture1234"\n' > "$F50"
H50="$(fhash "$F50")"
rc=0; L="$TMP/cpt50"; : > "$L"
run_cpt "$L" TOML_PATH="$F50" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
OUT50="$(cat "$O")"; UNTOUCHED50=no; [ "$(fhash "$F50")" = "$H50" ] && UNTOUCHED50=yes
rc2=0; run_cpt "$L" TOML_PATH="$F50" FAKE_LIST="$PIN_LIST" -- pin --theme 222 --env production || rc2=$?
if [ "$rc" -ne 0 ] && printf '%s' "$OUT50" | grep -q 'error=ambiguous_env' \
   && printf '%s' "$OUT50" | grep -q -- '--env' \
   && [ "$UNTOUCHED50" = "yes" ] \
   && [ "$rc2" -eq 0 ] && grep -q '^pin_env=production$' "$O" \
   && grep -qx 'theme = "222"' "$F50" \
   && grep -qx '# theme = "999001"  # fe:superseded' "$F50"; then ok
else bad P50-single-nondev-block "rc=$rc rc2=$rc2 untouched=$UNTOUCHED50 out=$(printf '%s' "$OUT50" | head -c 160 | tr '\n' ' ') toml=$(grep -v password "$F50" | tr '\n' ';')"; fi

# P51 (pin): a toml with no [environments.*] at all pins the top-level keys and says so —
# pin_env=- is the sentinel a caller can trust (no block name can ever be `-`)
F51="$CPTD/toml/pin-toplevel.toml"
printf 'store = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$F51"
rc=0; L="$TMP/cpt51"; : > "$L"
run_cpt "$L" TOML_PATH="$F51" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin=rewritten$' "$O" && grep -q '^pin_env=-$' "$O" \
   && grep -qx 'theme = "222"' "$F51" \
   && grep -qx '# theme = "111"  # fe:superseded' "$F51"; then ok
else bad P51-pin-toplevel "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F51" | tr '\n' ';')"; fi

# P51b (pin): …and when blocks exist but none is named dev/development, an uncommented top-level
# `theme =` BEFORE the first header is the fallback the ambiguity check yields to — the top-level
# line is what a bare `shopify theme dev` reads, and the named blocks stay untouched
F51B="$CPTD/toml/pin-toplevel-fb.toml"
printf 'theme = "111"\n\n[environments.production]\nstore = "acme-dev"\ntheme = "999001"\npassword = "shptka_fixture1234"\n' > "$F51B"
rc=0; L="$TMP/cpt51b"; : > "$L"
run_cpt "$L" TOML_PATH="$F51B" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^pin=rewritten$' "$O" && grep -q '^pin_env=-$' "$O" \
   && grep -qx 'theme = "222"' "$F51B" && grep -qx 'theme = "999001"' "$F51B" \
   && grep -qx '# theme = "111"  # fe:superseded' "$F51B"; then ok
else bad P51b-toplevel-fallback "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F51B" | tr '\n' ';')"; fi

# P52 (bug): --env only ever feeds the pin — accepted without --pin-toml it would be a silent
# no-op the caller reads as "the block I named was pinned". Refused on create and refresh alike,
# before any CLI call.
rc=0; L="$TMP/cpt52"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 111 --no-build --env dev || rc=$?
OUT52="$(cat "$O")"
rc2=0; run_cpt "$L" NO=1 -- create --name "PREVIEW-ENV" --no-build --env dev || rc2=$?
if [ "$rc" -ne 0 ] && printf '%s' "$OUT52" | grep -q 'error=--env requires --pin-toml' \
   && [ "$rc2" -ne 0 ] && grep -q 'error=--env requires --pin-toml' "$O" \
   && [ ! -s "$L" ]; then ok
else bad P52-env-requires-pin-toml "rc=$rc rc2=$rc2 out=$(head -c 160 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P43 (bug): a pin that CANNOT be written after a real theme was created must not take the run
# non-zero — the theme exists on the store by then, and a caller that never got `theme_id=`
# cannot reuse or delete it. Read-only directory = mktemp fails = the config is left alone.
PRO="$TMP/pin-ro"; mkdir -p "$PRO"; FRO="$PRO/shopify.theme.toml"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$FRO"
HRO="$(fhash "$FRO")"; chmod 555 "$PRO"
rc=0; L="$TMP/cpt43"; : > "$L"
run_cpt "$L" TOML_PATH="$FRO" -- create --name "PREVIEW-PIN2" --no-build --pin-toml || rc=$?
chmod 755 "$PRO"
if [ "$rc" -eq 0 ] && grep -q '^theme_id=222$' "$O" && grep -q '^pin=failed$' "$O" \
   && grep -q '^pin_error=' "$O" && [ "$(fhash "$FRO")" = "$HRO" ] \
   && [ "$(ls -a "$PRO" | grep -c 'fe-pin')" -eq 0 ]; then ok
else bad P43-create-pin-failure-nonfatal "rc=$rc out=$(tr '\n' ';' < "$O") left=$(ls -a "$PRO" | tr '\n' ' ')"; fi

# P44 (pin): standalone `pin` has nothing else to report, so the same write failure IS the
# result — it exits non-zero with error=pin_toml_failed and leaves the config untouched
chmod 555 "$PRO"
rc=0; L="$TMP/cpt44"; : > "$L"
run_cpt "$L" TOML_PATH="$FRO" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
chmod 755 "$PRO"
if [ "$rc" -ne 0 ] && grep -q 'error=pin_toml_failed' "$O" && [ "$(fhash "$FRO")" = "$HRO" ] \
   && [ "$(ls -a "$PRO" | grep -c 'fe-pin')" -eq 0 ]; then ok
else bad P44-pin-write-failure "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') left=$(ls -a "$PRO" | tr '\n' ' ')"; fi

# P45 (pin): the rewrite stages its temp file NEXT TO the config (same dir = an atomic rename
# that cannot cross a filesystem), so every run must take that dot-file away with it
if [ "$(ls -a "$CPTD/toml" | grep -c 'fe-pin')" -eq 0 ]; then ok
else bad P45-pin-no-temp-leftovers "left=$(ls -a "$CPTD/toml" | tr '\n' ' ')"; fi

# P46 (pin): TOML_PATH is the only file any of the cases above touched — the repo's own config
# still resolves to the fixture dev theme
rc=0; L="$TMP/cpt46"; : > "$L"; run_cpt "$L" NO=1 -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^dev_theme_id=111$' "$O"; then ok
else bad P46-repo-toml-untouched "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# P47 (bug): a SYMLINKED config is followed to its target — the atomic rename would otherwise
# replace the link with a regular file and unpin whatever the developer pointed it at. Its mode
# survives too: the file holds the Theme Access token and mktemp hands out 0600.
PSD="$TMP/pin-link"; mkdir -p "$PSD"
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\npassword = "shptka_fixture1234"\n' > "$PSD/real.toml"
chmod 640 "$PSD/real.toml"; ln -sf real.toml "$PSD/link.toml"
rc=0; L="$TMP/cpt47"; : > "$L"
run_cpt "$L" TOML_PATH="$PSD/link.toml" FAKE_LIST="$PIN_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && [ -L "$PSD/link.toml" ] && grep -qx 'theme = "222"' "$PSD/real.toml" \
   && [ "$(ls -l "$PSD/real.toml" | cut -c1-10)" = "-rw-r-----" ]; then ok
else bad P47-pin-symlinked-toml "rc=$rc link=$(ls -l "$PSD" | tr '\n' ';')"; fi

# ------------------------------- create-preview-theme.sh multi-environment READS --
# A multi-environment toml holds one store, token and theme id PER BLOCK. The store, the dev theme
# id and the Theme Access token used to be the first uncommented match in the WHOLE file — read
# before --env was even parsed — so `--env dev` listed and pushed against `[environments.production]`
# with the PRODUCTION token and then pinned the id into the dev block. The read now resolves the
# same block the pin does; the cases below assert WHICH store and token the CLI was handed.
ENV_TWO='[environments.production]
store = "store-a"
password = "shptka_prodAAA"
theme = "111"

[environments.dev]
store = "store-b"
password = "shptka_devBBB"
theme = "444"
'
# production + staging, two DIFFERENT stores and neither named dev/development
ENV_DIFF='[environments.production]
store = "store-a"
password = "shptka_prodAAA"
theme = "111"

[environments.staging]
store = "store-c"
password = "shptka_stgCCC"
theme = "333"
'
# the same two blocks naming ONE store: no choice can target the wrong one, so reading may stay
# file-ordered — the pin, which still cannot tell which block the dev server reads, may not
ENV_SAME='[environments.production]
store = "store-a"
password = "shptka_prodAAA"
theme = "111"

[environments.staging]
store = "store-a"
theme = "333"
'
ENV_LIST='[{"id":111,"name":"[PROD] theme","role":"unpublished"},{"id":333,"name":"[STG] theme","role":"unpublished"},{"id":222,"name":"[ABC-1] session","role":"unpublished"},{"id":444,"name":"[DEV] Kever","role":"development"},{"id":555,"name":"[ABC-2] session","role":"unpublished"},{"id":999,"name":"Live Theme","role":"live"}]'
env_toml() { printf '%s' "$2" > "$CPTD/toml/$1.toml"; printf '%s' "$CPTD/toml/$1.toml"; }

# P59 (blocker): `pin --theme <id> --env dev` vets the id against the DEV block's store with the DEV
# block's token, and the production block comes out byte-for-byte unchanged
F59="$(env_toml env-two-pin "$ENV_TWO")"
PROD59="$(sed -n '1,4p' "$F59" | cksum)"
rc=0; L="$TMP/cpt59"; : > "$L"
run_cpt "$L" TOML_PATH="$F59" FAKE_LIST="$ENV_LIST" -- pin --theme 222 --env dev || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^argv=theme list --store store-b --json --no-color$' "$L" \
   && grep -q '^token=shptka_devBBB$' "$L" && ! grep -q 'shptka_prodAAA' "$L" \
   && grep -q '^store=store-b$' "$O" && grep -q '^env=dev$' "$O" && grep -q '^pin_env=dev$' "$O" \
   && [ "$(sed -n '1,4p' "$F59" | cksum)" = "$PROD59" ] \
   && grep -q '^superseded_theme_id=444$' "$O" \
   && [ "$(grep -c '^theme = "222"$' "$F59")" -eq 1 ]; then ok
else bad P59-pin-env-reads-that-block "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep -v token "$L" | tr '\n' ';') toml=$(grep -v password "$F59" | tr '\n' ';')"; fi

# P59b (blocker): the same for `create --pin-toml --env dev` — the push itself must carry the dev
# block's store and token, or the preview theme is created on the production store
F59B="$(env_toml env-two-create "$ENV_TWO")"
rc=0; L="$TMP/cpt59b"; : > "$L"
run_cpt "$L" TOML_PATH="$F59B" FAKE_LIST="$ENV_LIST" -- create --name "PREVIEW-ENV" --no-build --pin-toml --env dev || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^argv=theme push --store store-b --unpublished --theme PREVIEW-ENV .*--json$' "$L" \
   && grep -q '^token=shptka_devBBB$' "$L" && ! grep -q 'shptka_prodAAA' "$L" \
   && grep -q '^theme_id=222$' "$O" && grep -q '^env=dev$' "$O" && grep -q '^pin_env=dev$' "$O" \
   && grep -q '^pin=rewritten$' "$O" \
   && grep -q '^theme = "111"$' "$F59B" && [ "$(grep -c '^theme = "222"$' "$F59B")" -eq 1 ]; then ok
else bad P59b-create-env-pushes-that-store "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep -v token "$L" | tr '\n' ';') toml=$(grep -v password "$F59B" | tr '\n' ';')"; fi

# P59c (blocker): and for `refresh --pin-toml --env production` — the named block is the LAST one
# here, so a reader that still resolved by file order could not pass this one either
F59C="$(env_toml env-two-refresh '[environments.dev]
store = "store-b"
password = "shptka_devBBB"
theme = "444"

[environments.production]
store = "store-a"
password = "shptka_prodAAA"
theme = "111"
')"
rc=0; L="$TMP/cpt59c"; : > "$L"
run_cpt "$L" TOML_PATH="$F59C" FAKE_LIST="$ENV_LIST" -- refresh --theme 555 --no-build --pin-toml --env production || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^argv=theme push --store store-a --theme 555 .*--json$' "$L" \
   && grep -q '^token=shptka_prodAAA$' "$L" && ! grep -q 'shptka_devBBB' "$L" \
   && grep -q '^env=production$' "$O" && grep -q '^pin_env=production$' "$O" \
   && grep -q '^superseded_theme_id=111$' "$O" \
   && grep -q '^theme = "444"$' "$F59C" && [ "$(grep -c '^theme = "555"$' "$F59C")" -eq 1 ]; then ok
else bad P59c-refresh-env-production "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep -v token "$L" | tr '\n' ';') toml=$(grep -v password "$F59C" | tr '\n' ';')"; fi

# P59d: with no --env at all the default resolution is the pin's — `dev`, by name — so the store
# reported and listed against is the dev block's, not the file's first
F59D="$(env_toml env-two-info "$ENV_TWO")"
rc=0; L="$TMP/cpt59d"; : > "$L"
run_cpt "$L" TOML_PATH="$F59D" FAKE_LIST="$ENV_LIST" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-b$' "$O" && grep -q '^env=dev$' "$O" \
   && grep -q '^dev_theme_id=444$' "$O" \
   && grep -q '^argv=theme list --store store-b --json --no-color$' "$L"; then ok
else bad P59d-default-picks-dev "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep -v token "$L" | tr '\n' ';')"; fi

# P59e (blocker): different stores and no block named dev/development — the run is refused BEFORE
# the CLI is touched (a wrong-store push cannot be taken back) and nothing is written
F59E="$(env_toml env-diff "$ENV_DIFF")"
H59E="$(fhash "$F59E")"
rc=0; L="$TMP/cpt59e"; : > "$L"
run_cpt "$L" TOML_PATH="$F59E" FAKE_LIST="$ENV_LIST" -- refresh --theme 555 --no-build || rc=$?
OUT59E="$(cat "$O")"
rc2=0; L2="$TMP/cpt59e2"; : > "$L2"
run_cpt "$L2" TOML_PATH="$F59E" FAKE_LIST="$ENV_LIST" -- info || rc2=$?
OUT59E2="$(cat "$O")"
if [ "$rc" -ne 0 ] && [ "$rc2" -ne 0 ] \
   && printf '%s' "$OUT59E" | grep -q '^error=ambiguous_env envs=production staging ' \
   && grep -q '^error=ambiguous_env' "$O" \
   && [ ! -s "$L" ] && [ ! -s "$L2" ] && [ "$(fhash "$F59E")" = "$H59E" ]; then ok
else bad P59e-ambiguous-refused-before-cli "rc=$rc rc2=$rc2 out=$(printf '%s' "$OUT59E" | head -c 200 | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")$(tr '\n' ';' < "$L2")"; fi

# P59e2 (bug): the escape hatch the refusal names has to be one THIS invocation can take —
# `re-run with --env <name>` on a `refresh` without --pin-toml is refused by the very next run
# (`--env requires --pin-toml`), so the message named a loop, not a fix
if printf '%s' "$OUT59E" | grep -q 'SHOPIFY_FLAG_ENVIRONMENT=<name>' \
   && printf '%s' "$OUT59E" | grep -q -- '--pin-toml --env <name>' \
   && printf '%s' "$OUT59E2" | grep -q 'SHOPIFY_FLAG_ENVIRONMENT=<name> (this subcommand takes no --env)'; then ok
else bad P59e2-fix-is-takeable "refresh=$(printf '%s' "$OUT59E" | head -c 260 | tr '\n' ' ') info=$(printf '%s' "$OUT59E2" | head -c 200 | tr '\n' ' ')"; fi

# P59e3: and each named remedy actually runs — the env var for a plain refresh, `--pin-toml --env`
# for the pinning one; both on the file that just refused
rc=0; L="$TMP/cpt59e3"; : > "$L"
run_cpt "$L" TOML_PATH="$F59E" SHOPIFY_FLAG_ENVIRONMENT=staging FAKE_LIST="$ENV_LIST" -- refresh --theme 555 --no-build || rc=$?
rc2=0; L2="$TMP/cpt59e4"; : > "$L2"
run_cpt "$L2" TOML_PATH="$F59E" FAKE_LIST="$ENV_LIST" -- refresh --theme 555 --no-build --pin-toml --env production || rc2=$?
if [ "$rc" -eq 0 ] && grep -q '^argv=theme push --store store-c --theme 555 ' "$L" \
   && grep -q '^token=shptka_stgCCC$' "$L" \
   && [ "$rc2" -eq 0 ] && grep -q '^argv=theme push --store store-a --theme 555 ' "$L2" \
   && grep -q '^pin_env=production$' "$O"; then ok
else bad P59e3-named-remedy-runs "rc=$rc rc2=$rc2 log=$(grep -v token "$L" | tr '\n' ';') log2=$(grep -v token "$L2" | tr '\n' ';') out=$(tr '\n' ';' < "$O")"; fi

# P59f (pin): the same two blocks naming ONE store keep working exactly as they did — file-ordered
# reads (`env=*`) — while the PIN still refuses: which block `shopify theme dev` reads is unknown,
# and only the pin has to answer that
F59F="$(env_toml env-same "$ENV_SAME")"
H59F="$(fhash "$F59F")"
rc=0; L="$TMP/cpt59f"; : > "$L"
run_cpt "$L" TOML_PATH="$F59F" FAKE_LIST="$ENV_LIST" -- info || rc=$?
rc2=0; L2="$TMP/cpt59f2"; : > "$L2"
run_cpt "$L2" TOML_PATH="$F59F" FAKE_LIST="$ENV_LIST" -- refresh --theme 555 --no-build || rc2=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-a$' "$O" && grep -q '^env=\*$' "$O" \
   && [ "$rc2" -eq 0 ] && grep -q '^argv=theme push --store store-a --theme 555 ' "$L2" \
   && grep -q '^token=shptka_prodAAA$' "$L2"; then ok
else bad P59f-same-store-file-order "rc=$rc rc2=$rc2 out=$(tr '\n' ';' < "$O") log=$(grep -v token "$L2" | tr '\n' ';')"; fi
rc=0; L="$TMP/cpt59f3"; : > "$L"
run_cpt "$L" TOML_PATH="$F59F" FAKE_LIST="$ENV_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'error=ambiguous_env' "$O" && [ "$(fhash "$F59F")" = "$H59F" ]; then ok
else bad P59f2-same-store-pin-still-refused "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi

# P59g: $SHOPIFY_FLAG_ENVIRONMENT is the block selector `shopify theme dev -e` reads, so it is the
# default here too — and an explicit --env still wins over it
F59G="$(env_toml env-two-flag "$ENV_TWO")"
rc=0; L="$TMP/cpt59g"; : > "$L"
run_cpt "$L" TOML_PATH="$F59G" SHOPIFY_FLAG_ENVIRONMENT=production FAKE_LIST="$ENV_LIST" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-a$' "$O" && grep -q '^env=production$' "$O" \
   && grep -q '^dev_theme_id=111$' "$O"; then ok
else bad P59g-flag-environment-default "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/cpt59g2"; : > "$L"
run_cpt "$L" TOML_PATH="$F59G" SHOPIFY_FLAG_ENVIRONMENT=production FAKE_LIST="$ENV_LIST" -- pin --theme 222 --env dev || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^env=dev$' "$O" && grep -q '^pin_env=dev$' "$O" \
   && grep -q '^token=shptka_devBBB$' "$L" && ! grep -q 'shptka_prodAAA' "$L"; then ok
else bad P59g2-explicit-env-wins "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep -v token "$L" | tr '\n' ';')"; fi

# P59h: a block name that is not in the file is a typo, not an invitation to fall back to another
# block — refused before any CLI call, nothing written
F59H="$(env_toml env-two-typo "$ENV_TWO")"
H59H="$(fhash "$F59H")"
rc=0; L="$TMP/cpt59h"; : > "$L"
run_cpt "$L" TOML_PATH="$F59H" FAKE_LIST="$ENV_LIST" -- pin --theme 222 --env nosuch || rc=$?
if [ "$rc" -ne 0 ] && grep -q '^error=env_not_found env=nosuch ' "$O" \
   && grep -q 'production dev' "$O" && [ ! -s "$L" ] && [ "$(fhash "$F59H")" = "$H59H" ]; then ok
else bad P59h-env-not-found "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P59i: top-level keys before the first header are what a bare `shopify theme dev` reads, so they
# win over a named block the file also carries (env=-)
F59I="$(env_toml env-toplevel 'store = "store-top"
theme = "444"
password = "shptka_topTTT"

[environments.production]
store = "store-a"
theme = "111"
password = "shptka_prodAAA"
')"
rc=0; L="$TMP/cpt59i"; : > "$L"
run_cpt "$L" TOML_PATH="$F59I" FAKE_LIST="$ENV_LIST" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-top$' "$O" && grep -q '^env=-$' "$O" \
   && grep -q '^dev_theme_id=444$' "$O" && grep -q '^token=shptka_topTTT$' "$L"; then ok
else bad P59i-toplevel-wins "rc=$rc out=$(tr '\n' ';' < "$O") log=$(grep -v token "$L" | tr '\n' ';')"; fi

# P59j (blocker): a block that carries no password of its own must not borrow another STORE's
# token — a Theme Access token is minted per store, so the borrowed one authenticates nothing here.
# No token reaches the CLI: the run goes out on the CLI's logged-in session.
F59J="$(env_toml env-notoken '[environments.production]
store = "store-a"
password = "shptka_prodAAA"
theme = "111"

[environments.dev]
store = "store-b"
theme = "444"
')"
rc=0; L="$TMP/cpt59j"; : > "$L"
run_cpt "$L" TOML_PATH="$F59J" FAKE_LIST="$ENV_LIST" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-b$' "$O" && grep -q '^auth=cli-session$' "$O" \
   && ! grep -q 'shptka_prodAAA' "$L" && ! grep '^token=' "$L" | grep -qv '^token=<unset>$'; then ok
else bad P59j-no-cross-store-token "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(tr '\n' ';' < "$L")"; fi

# P59k (blocker): the same for the TOP-LEVEL keys — a block that omits `password` must not borrow
# the store-a token sitting above the first header. The whole run (list, pull, two pushes) used to
# go out against store-b carrying store-a's Theme Access token.
F59K="$(env_toml env-topmix 'store = "store-a"
password = "shptka_topAAA"
theme = "111"

[environments.dev]
store = "store-b"
theme = "444"
')"
rc=0; L="$TMP/cpt59k"; : > "$L"
run_cpt "$L" TOML_PATH="$F59K" FAKE_LIST="$ENV_LIST" -- create --name "PREVIEW-TOPMIX" --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=store-b$' "$O" && grep -q '^auth=cli-session$' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -ge 1 ] && ! grep '^token=' "$L" | grep -qv '^token=<unset>$'; then ok
else bad P59k-no-toplevel-cross-store-token "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ') calls=$(grep -v token "$L" | tr '\n' ';') borrowed=$(grep -c 'shptka_topAAA' "$L" 2>/dev/null || true)"; fi

# P59m: $SHOPIFY_FLAG_ENVIRONMENT selects the block the pin WRITES, not only the one it reads —
# the two are one resolution, so an exported value redirects the rewrite into that block (here
# production, while a `dev` block exists) and leaves the other one byte-identical
F59M="$(env_toml env-two-flagpin "$ENV_TWO")"
DEV59M="$(printf '[environments.dev]\nstore = "store-b"\npassword = "shptka_devBBB"\ntheme = "444"\n' | cksum)"
rc=0; L="$TMP/cpt59m"; : > "$L"
run_cpt "$L" TOML_PATH="$F59M" SHOPIFY_FLAG_ENVIRONMENT=production FAKE_LIST="$ENV_LIST" -- pin --theme 222 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^env=production$' "$O" && grep -q '^pin_env=production$' "$O" \
   && ! grep -q '^warn=pin_env_mismatch' "$O" \
   && grep -q '^superseded_theme_id=111$' "$O" \
   && grep -q 'fe:superseded' "$F59M" \
   && [ "$(grep -c '^theme = "222"$' "$F59M")" -eq 1 ] \
   && [ "$(sed -n '/^\[environments.dev\]/,$p' "$F59M" | cksum)" = "$DEV59M" ]; then ok
else bad P59m-flag-environment-pin-target "rc=$rc out=$(tr '\n' ';' < "$O") toml=$(grep -v password "$F59M" | tr '\n' ';')"; fi

# P60 (bug): `--help` used to fall through to the unknown-command refusal — behind the CLI, jq and
# shopify.theme.toml checks, so "how do I call this" could not be answered outside a theme repo at
# all. It prints the header's own `# Usage:` block (two hand-maintained copies of a call shape are
# two copies free to disagree) from a directory with no toml, and touches nothing.
CPTH="$TMP/cpt-help"; mkdir -p "$CPTH"
CPTHH="$TMP/cpt-usage-header"
awk '/^# Usage:/ { f = 1 } f { if ($0 == "#" || $0 !~ /^#( |$)/) exit; sub(/^# ?/, ""); print }' \
  "$CPT" > "$CPTHH"
for ha in --help -h; do
  rc=0; L="$TMP/cpt60$ha"; : > "$L"
  run_cpt_at "$CPTH" "$CPTD/shim:$PATH" "$L" NO=1 -- "$ha" || rc=$?
  if [ "$rc" -eq 0 ] && [ ! -s "$E" ] && [ ! -s "$L" ] \
     && [ "$(wc -l < "$CPTHH" | tr -d ' ')" -eq 13 ] && sed '$d' "$O" | diff -q - "$CPTHH" >/dev/null; then ok
  else bad "P60-help[$ha]" "rc=$rc diff=$(sed '$d' "$O" | diff - "$CPTHH" | head -c 300 | tr '\n' ';') err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
done
# P60b: the pointer line that follows it names where the full contract lives
if [ "$(tail -1 "$O")" = "Full contract: the header of $CPTD/cpt.sh" ]; then ok
else bad P60b-help-pointer "tail=$(tail -1 "$O")"; fi
# P60c: --help after a subcommand, and among its args, is still a usage question — the store is
# never touched and the mutating argv it rode in on is not carried out
for hc in "refresh --help" "pin -h" "refresh --theme 555 --help" "create --name X --pin-toml --help"; do
  rc=0; L="$TMP/cpt60c"; : > "$L"
  run_cpt "$L" NO=1 -- $hc || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^Usage:' "$O" && [ ! -s "$L" ]; then ok
  else bad "P60c-help[$hc]" "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
done
# P60d: a genuinely unknown command still gets its one-line refusal — now naming --help rather
# than reprinting the synopsis
rc=0; L="$TMP/cpt60d"; : > "$L"
run_cpt "$L" NO=1 -- bogus || rc=$?
if [ "$rc" -eq 1 ] \
   && grep -q "^error=unknown_command cmd='bogus' (use info|create|refresh|pin; --help prints usage)$" "$O" \
   && [ ! -s "$L" ]; then ok
else bad P60d-unknown-command-trailer "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# …and so does no command at all
rc=0; L="$TMP/cpt60e"; : > "$L"
run_cpt "$L" NO=1 -- || rc=$?
if [ "$rc" -eq 1 ] && grep -q "^error=unknown_command cmd='' (use info|create|refresh|pin; --help prints usage)$" "$O"; then ok
else bad P60e-no-command-trailer "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
# P60f: the per-subcommand refusals are the ones a real typo hits, so they name the way out too
for uc in "refresh --thme 123" "create --name X --pintoml" "pin --theme 555 --nope"; do
  rc=0; L="$TMP/cpt60f"; : > "$L"
  run_cpt "$L" NO=1 -- $uc || rc=$?
  if [ "$rc" -eq 1 ] && grep -q '^error=unknown arg: --' "$O" && grep -q -- '--help prints usage' "$O" \
     && [ ! -s "$L" ]; then ok
  else bad "P60f-unknown-arg[$uc]" "rc=$rc out=$(head -c 200 "$O" | tr '\n' ' ')"; fi
done
# P60g (drift guard): every flag the three parse loops accept is spelled in that usage block — a
# `--foo)` arm added without a block update leaves --help lying about the accepted set. The floor
# fails an extraction that silently matched nothing.
CPTF="$(awk '/^ *while \[ \$# -gt 0 \]; do/ { f = 1 } f && /^ *done$/ { f = 0 } f && match($0, /^ *--[a-z-]+\)/) { s = substr($0, RSTART, RLENGTH); sub(/^ */, "", s); sub(/\)$/, "", s); print s }' "$CPT" | sort -u)"
missing=""; n=0
for fl in $CPTF; do n=$((n + 1)); grep -q -- "${fl}[^a-z-]" "$CPTHH" || missing="$missing $fl"; done
if [ "$n" -ge 9 ] && [ -z "$missing" ]; then ok
else bad P60g-usage-lists-flags "n=$n missing=[$missing]"; fi
# P60h: the scan is positional, which the header states outright — a flag VALUE of `-h` reads as a
# usage question, and the mutating argv it rode in on is not carried out
rc=0; L="$TMP/cpt60h"; : > "$L"
run_cpt "$L" NO=1 -- create --name -h --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^Usage:' "$O" && [ ! -s "$L" ] \
   && grep -q 'VALUE of `-h`' "$CPT"; then ok
else bad P60h-help-in-value-position "rc=$rc out=$(head -c 160 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# P63: --store names the store to talk to (theme-json.sh's flag and precedence). A preview theme on a
# brand's OTHER regional store used to be unreachable: refresh listed the toml's store, died
# theme_not_found, and the caller fell back to a raw `shopify theme push` with no guard at all.
UK_LIST='[{"id":777,"name":"[ABC-1] UK","role":"unpublished"},{"id":888,"name":"Live UK","role":"live"}]'
# P63a: a foreign store gets every call and only the env token — the toml's password is the other
# store's — and the dev theme (absent from this listing) is not vetted there: refresh is code only
rc=0; L="$TMP/cpt63a"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_uk FAKE_LIST="$UK_LIST" -- refresh --store acme-uk --theme 777 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=777$' "$O" && grep -q '^store=acme-uk$' "$O" \
   && [ "$(grep -c '^argv=' "$L")" -ge 2 ] && ! grep '^argv=' "$L" | grep -qv -- '--store acme-uk ' \
   && ! grep '^token=' "$L" | grep -qv '^token=shptka_uk$' && ! grep -q 'dev_theme_not_found' "$O"; then ok
else bad P63a-store-handle-refresh "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# P63b: the domain / https:// URL forms parse too, and one naming the TOML's store in another
# spelling is that store — its token, its dev theme, no note
rc=0; L="$TMP/cpt63b"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_uk FAKE_LIST="$UK_LIST" -- refresh --theme 777 --no-build --store https://acme-uk.myshopify.com/ || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-uk.myshopify.com$' "$O" \
   && grep -q -- '^argv=theme push --store acme-uk.myshopify.com --theme 777 ' "$L"; then ok
else bad P63b-store-domain-refresh "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
rc=0; L="$TMP/cpt63b2"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_uk -- info --store acme-dev.myshopify.com || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^dev_theme_id=111$' "$O" && ! grep -q '^note=dev_theme_other_store' "$O" \
   && grep -q '^token=shptka_fixture1234$' "$L"; then ok
else bad P63b2-toml-store-other-spelling "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# P63c: $SHOPIFY_STORE is the default, --store wins over it; `info` on a foreign store says where
# the dev theme lives
rc=0; L="$TMP/cpt63c"; : > "$L"
run_cpt "$L" SHOPIFY_STORE=acme-uk SHOPIFY_CLI_THEME_TOKEN=shptka_uk FAKE_LIST="$UK_LIST" -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-uk$' "$O" && grep -q '^note=dev_theme_other_store toml_store=acme-dev ' "$O" \
   && grep -q -- 'create --name "<name>" --duplicate-of <a theme on acme-uk> --store acme-uk' "$O"; then ok
else bad P63c-shopify-store-env "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt63c2"; : > "$L"
run_cpt "$L" SHOPIFY_STORE=acme-other SHOPIFY_CLI_THEME_TOKEN=shptka_uk FAKE_LIST="$UK_LIST" -- info --store acme-uk || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-uk$' "$O"; then ok
else bad P63c2-flag-beats-env "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi
# P63d: no env token for a foreign store — the toml's password never goes along (it would only reach
# the CLI as an opaque 401); the refresh runs on the CLI's logged-in session instead
rc=0; L="$TMP/cpt63d"; : > "$L"
run_cpt "$L" FAKE_LIST="$UK_LIST" -- refresh --store acme-uk --theme 777 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -A1 '^store=acme-uk$' "$O" | grep -q '^auth=cli-session$' \
   && grep -q 'argv=theme push --store acme-uk --theme 777' "$L" \
   && ! grep -q 'shptka_fixture1234' "$L" && ! grep '^token=' "$L" | grep -qv '^token=<unset>$'; then ok
else bad P63d-foreign-store-cli-session "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# P63d2: an env token still wins over the session on a foreign store
rc=0; L="$TMP/cpt63d2"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_uk FAKE_LIST="$UK_LIST" -- refresh --store acme-uk --theme 777 --no-build || rc=$?
if [ "$rc" -eq 0 ] && ! grep -q '^auth=' "$O" && ! grep '^token=' "$L" | grep -qv '^token=shptka_uk$'; then ok
else bad P63d2-foreign-env-token-wins "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# P63d3: a session the store refuses — not logged in (the CLI cannot prompt without a TTY), or an
# account without access to it — names the session and both ways out; the token hint stays silent
H63D3='^hint=no Theme Access token for acme-uk.myshopify.com and the Shopify CLI session cannot reach it — run `shopify auth login` with an account that has access to acme-uk.myshopify.com (or `shopify auth logout` first if the wrong account is logged in), or export SHOPIFY_CLI_THEME_TOKEN with acme-uk.myshopify.com'"'"'s own Theme Access password$'
for msg in '' 'Failed to prompt: To run this command, log in to Shopify.' 'You are not authorized to use the CLI to develop in the provided store.'; do
  rc=0; L="$TMP/cpt63d3"; : > "$L"
  run_cpt "$L" FAKE_REJECT_STORE=acme-uk FAKE_REJECT_MSG="$msg" -- refresh --store acme-uk --theme 777 --no-build || rc=$?
  if [ "$rc" -eq 1 ] && grep -q '^error=refresh_unverifiable theme=777 store=acme-uk' "$O" && grep -q "$H63D3" "$O" \
     && ! grep -q 'minted PER STORE' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
  else bad "P63d3-session-auth-hint[${msg:-default}]" "rc=$rc out=$(head -c 400 "$O" | tr '\n' ' ')"; fi
done
# P63d4: session wording on a TOKEN run is not an auth rejection of that token — no hint
rc=0; L="$TMP/cpt63d4"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_uk FAKE_REJECT_STORE=acme-uk FAKE_REJECT_MSG='Failed to prompt: To run this command, log in to Shopify.' \
  -- refresh --store acme-uk --theme 777 --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=refresh_unverifiable' "$O" && ! grep -q '^hint=no Theme Access\|^hint=a Theme Access' "$O"; then ok
else bad P63d4-session-wording-token-run "rc=$rc out=$(head -c 400 "$O" | tr '\n' ' ')"; fi
# P63e: a token the store rejects says it is minted PER STORE and where it came from — on the
# listing refusal and on the push failure alike; a toml token is told to fix the toml
H63E='^hint=a Theme Access token is minted PER STORE — this one came from \$SHOPIFY_CLI_THEME_TOKEN and the request went to acme-uk.myshopify.com, .*export SHOPIFY_CLI_THEME_TOKEN with acme-uk.myshopify.com'"'"'s own'
rc=0; L="$TMP/cpt63e"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_wrong FAKE_REJECT_STORE=acme-uk -- refresh --store acme-uk --theme 777 --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=refresh_unverifiable theme=777 store=acme-uk' "$O" && grep -q "$H63E" "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad P63e-auth-hint-listing "rc=$rc out=$(head -c 400 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt63e2"; : > "$L"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_wrong FAKE_REJECT_STORE=acme-uk -- refresh --store acme-uk --theme 777 --no-build --allow-unverified || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=refresh_push_failed' "$O" && grep -q "$H63E" "$O"; then ok
else bad P63e2-auth-hint-push "rc=$rc out=$(head -c 400 "$O" | tr '\n' ' ')"; fi
rc=0; L="$TMP/cpt63e3"; : > "$L"
run_cpt "$L" FAKE_REJECT_STORE=acme-dev -- refresh --theme 555 --no-build --allow-unverified || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=refresh_push_failed' "$O" \
   && grep -q '^hint=a Theme Access token is minted PER STORE — this one came from shopify.theme.toml and the request went to acme-dev.myshopify.com, .*the password= in shopify.theme.toml is not' "$O"; then ok
else bad P63e3-auth-hint-toml-token "rc=$rc out=$(head -c 400 "$O" | tr '\n' ' ')"; fi
# P63f: create on a foreign store is refused before the build — the settings source is on the toml's
# store, and a fresh theme without its settings has no templates (every page 404s)
rc=0; L="$TMP/cpt63f"; : > "$L"; BM="$TMP/cpt63f.build"; rm -f "$BM"
run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_uk CPT_BUILD_MARK="$BM" -- create --name "[ABC-1] UK" --reuse --store acme-uk || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=overlay_store_mismatch store=acme-uk (--store) toml_store=acme-dev dev_theme=111 ' "$O" \
   && grep -q 'refresh --store acme-uk --theme <id>' "$O" && [ ! -s "$L" ] && [ ! -e "$BM" ]; then ok
else bad P63f-create-foreign-refused "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# P63g: a pin on a foreign store is refused — the block it writes names the other store
TOMLH63="$(cksum < "$CPTD/repo/shopify.theme.toml")"
for pc in "pin --theme 777 --store acme-uk" "refresh --theme 777 --no-build --pin-toml --store acme-uk"; do
  rc=0; L="$TMP/cpt63g"; : > "$L"
  run_cpt "$L" SHOPIFY_CLI_THEME_TOKEN=shptka_uk FAKE_LIST="$UK_LIST" -- $pc || rc=$?
  if [ "$rc" -eq 1 ] && grep -q '^error=pin_store_mismatch store=acme-uk (--store) toml_store=acme-dev ' "$O" && [ ! -s "$L" ] \
     && [ "$(cksum < "$CPTD/repo/shopify.theme.toml")" = "$TOMLH63" ]; then ok
  else bad "P63g-pin-foreign-refused[$pc]" "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi
done
# P63f2: a refusal caused by an exported $SHOPIFY_STORE says so — a stale export for another project
# otherwise reads as an unexplained refusal — and names a block selector this subcommand takes
rc=0; L="$TMP/cpt63f2"; : > "$L"
run_cpt "$L" SHOPIFY_STORE=acme-uk SHOPIFY_CLI_THEME_TOKEN=shptka_uk -- create --name "[ABC-1] UK" --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=overlay_store_mismatch store=acme-uk (\$SHOPIFY_STORE — unset it if it was exported for another project) toml_store=acme-dev ' "$O" \
   && grep -q 'whose store is acme-uk: export SHOPIFY_FLAG_ENVIRONMENT=<name>' "$O" && [ ! -s "$L" ]; then ok
else bad P63f2-overlay-refusal-names-source "rc=$rc out=$(head -c 400 "$O" | tr '\n' ' ')"; fi
# P63h: theme_not_found names the other-store way out — refresh re-runs with --store; a pin can only
# land in the block naming that store, so it is pointed there instead of into pin_store_mismatch
H63H_REFRESH='pass --store <handle> (a `\*.myshopify.com` preview URL'"'"'s host or the editor URL'"'"'s `/store/<handle>/` names it)$'
H63H_PIN='a pin can only go into the toml block whose store it is (`--env <that block>`, or `--store <handle>` when a block names that store)$'
for nc in "refresh --theme 333 --no-build" "pin --theme 333"; do
  case "$nc" in refresh*) H="$H63H_REFRESH" ;; *) H="$H63H_PIN" ;; esac
  rc=0; L="$TMP/cpt63h"; : > "$L"
  run_cpt "$L" FAKE_LIST='[{"id":111,"name":"[DEV] Kever","role":"development"}]' -- $nc || rc=$?
  if [ "$rc" -eq 1 ] && grep -q '^error=theme_not_found theme=333 store=acme-dev — .* or the id lives on another store: ' "$O" \
     && grep -q -- "$H" "$O"; then ok
  else bad "P63h-not-found-store-hint[$nc]" "rc=$rc out=$(head -c 400 "$O" | tr '\n' ' ')"; fi
done
# P63i: in a toml whose blocks name different stores, --store picks the block that names it — its
# token and its dev theme — where the bare run is ambiguous_env
F63I="$TMP/cpt63i.toml"
printf '[environments.us]\nstore = "acme-us"\ntheme = "111"\npassword = "shptka_us"\n\n[environments.uk]\nstore = "acme-uk"\ntheme = "444"\npassword = "shptka_ukblock"\n' > "$F63I"
rc=0; L="$TMP/cpt63i"; : > "$L"
run_cpt "$L" TOML_PATH="$F63I" -- info --store acme-uk.myshopify.com || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^env=uk$' "$O" && grep -q '^dev_theme_id=444$' "$O" && ! grep -q '^note=' "$O" \
   && grep -q '^token=shptka_ukblock$' "$L"; then ok
else bad P63i-store-picks-block "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
rc=0; L="$TMP/cpt63i2"; : > "$L"
run_cpt "$L" TOML_PATH="$F63I" -- info || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=ambiguous_env' "$O"; then ok
else bad P63i2-bare-still-ambiguous "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ')"; fi
# P63k: a toml with no `store =` line has no store to be foreign to — --store fills it, and the
# toml's own password still authenticates
F63K="$TMP/cpt63k.toml"
printf 'theme = "111"\npassword = "shptka_nostore"\n' > "$F63K"
rc=0; L="$TMP/cpt63k"; : > "$L"
run_cpt "$L" TOML_PATH="$F63K" -- info --store acme-uk || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^store=acme-uk$' "$O" && ! grep -q '^note=dev_theme_other_store' "$O" \
   && grep -q '^token=shptka_nostore$' "$L"; then ok
else bad P63k-storeless-toml-not-foreign "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi
# P63l: the auth-rejection matcher is theme-json.sh's, byte for byte — a fix to one must reach both
AUTH_RE="$(grep -o "grep -qiE '[^']*401[^']*'" "$CPT" | head -1)"
if [ -n "$AUTH_RE" ] && grep -qF -- "$AUTH_RE" "$TJ"; then ok
else bad P63l-auth-matcher-drift "cpt=[$AUTH_RE]"; fi
# P63j: --store as the last arg is a usage error, not a silent run against the toml store
rc=0; L="$TMP/cpt63j"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 777 --no-build --store || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=missing value for --store$' "$O" && [ ! -s "$L" ]; then ok
else bad P63j-store-missing-value "rc=$rc out=$(head -c 240 "$O" | tr '\n' ' ') log=$(tr '\n' ';' < "$L")"; fi

# ------------------------------------------- fix-breaking-changes banner handling --
FB="$TMP/fb"; mkdir -p "$FB/templates/customers" "$FB/config" "$FB/scripts"
printf '/* banner\n * auto-generated by Shopify\n*/\n{"current":{"x":1}}\n' > "$FB/config/settings_data.json"
printf '{"sections":{}}\n' > "$FB/templates/index.json"
printf '{"sections":{}}\n' > "$FB/templates/customers/account.json"
cp "$FBC" "$FB/scripts/fix-breaking-changes.js"
rc=0; (cd "$FB" && node scripts/fix-breaking-changes.js) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'Error processing' "$O" "$E"; then ok; else bad F1-banner-config "rc=$rc :: $(grep 'Error processing' "$O" "$E" | head -2)"; fi
if head -1 "$FB/config/settings_data.json" | grep -q '/\* banner'; then ok; else bad F2-banner-preserved "banner lost: $(head -1 "$FB/config/settings_data.json")"; fi

# ---- session-theme.sh: the shared pin/un-pin library ----
# The library is exercised in-process by every P* case (create-preview-theme.sh sources it) and by
# the WT cases (worktree-theme.sh runs it). What is left is its own command surface: the exit codes
# worktree-theme.sh reads, the silence its stdout owes a file holding the Theme Access token, and
# the markers an fnd-era pin left behind.
STD="$TMP/st"; mkdir -p "$STD"

# S1: the CLI reverts a rewrite, answers 0 and says nothing at all — a caller that does not
# redirect this stdout, so a printed line would land in the key=value stream a skill relays
printf '[environments.development]\nstore = "acme-dev"\n# theme = "111"  # fe:superseded\ntheme = "777"\npassword = "shptka_fixture1234"\n' > "$STD/s1.toml"
rc=0; "$BASH_BIN" "$STL" unpin "$STD/s1.toml" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$O" ] \
   && grep -q '^theme = "111"$' "$STD/s1.toml" && grep -q '^# theme = "777"$' "$STD/s1.toml" \
   && ! grep -q 'fe:superseded' "$STD/s1.toml" \
   && grep -q '^password = "shptka_fixture1234"$' "$STD/s1.toml"; then ok
else bad S1-cli-unpin-reverts "rc=$rc out=$(head -c 120 "$O" | grep -v password | tr '\n' ' ') err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# S2: never pinned → 1, and the file is byte-identical (the copy a worktree keeps as it came)
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\n' > "$STD/s2.toml"
st_before="$(fhash "$STD/s2.toml")"
rc=0; "$BASH_BIN" "$STL" unpin "$STD/s2.toml" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 1 ] && [ ! -s "$O" ] && [ "$(fhash "$STD/s2.toml")" = "$st_before" ]; then ok
else bad S2-cli-unpin-nothing-to-revert "rc=$rc out=$(head -c 120 "$O" | grep -v password | tr '\n' ' ')"; fi

# S3: an absent config is "nothing to revert", not a crash — a worktree with no toml at all is a
# state worktree-theme.sh reports and carries on from
rc=0; "$BASH_BIN" "$STL" unpin "$STD/nope.toml" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 1 ] && [ ! -s "$O" ]; then ok
else bad S3-cli-unpin-absent "rc=$rc out=$(head -c 120 "$O" | grep -v password | tr '\n' ' ')"; fi

# S4: nothing else is dispatchable — a bare run, an unknown subcommand and a pathless `unpin` all
# stop at the usage line, and the `pin` attempt writes nothing
st_s1_before="$(fhash "$STD/s1.toml")"
st_usage_ok=1
for st_case in bare pin pathless; do
  case "$st_case" in bare) set -- ;; pin) set -- pin "$STD/s1.toml" ;; pathless) set -- unpin ;; esac
  rc=0; "$BASH_BIN" "$STL" "$@" >"$O" 2>"$E" || rc=$?
  [ "$rc" -eq 2 ] || st_usage_ok=0
  grep -q '^error=usage: session-theme.sh unpin <toml> (--help prints usage)$' "$O" || st_usage_ok=0
done
if [ "$st_usage_ok" -eq 1 ] && [ "$(fhash "$STD/s1.toml")" = "$st_s1_before" ]; then ok
else bad S4-cli-usage "usage contract broken :: rc=$rc out=$(head -c 120 "$O" | grep -v password | tr '\n' ' ')"; fi

# S4b (drift guard): `--help` / `-h` answer with the header's own `# Usage:` block, rc 0
STH="$TMP/st-usage-header"
awk '/^# Usage:/ { f = 1 } f { if ($0 == "#" || $0 !~ /^#( |$)/) exit; sub(/^# ?/, ""); print }' \
  "$STL" > "$STH"
for ha in --help -h; do
  rc=0; "$BASH_BIN" "$STL" "$ha" >"$O" 2>"$E" || rc=$?
  if [ "$rc" -eq 0 ] && [ ! -s "$E" ] && [ "$(head -1 "$O")" = "Usage:" ] \
     && [ "$(wc -l < "$STH" | tr -d ' ')" -ge 4 ] && sed '$d' "$O" | diff -q - "$STH" >/dev/null \
     && [ "$(tail -1 "$O")" = "Full contract: the header of $STL" ]; then ok
  else bad "S4b-help[$ha]" "rc=$rc diff=$(sed '$d' "$O" | diff - "$STH" | head -c 300 | tr '\n' ';') err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
done

# S4c: `--help` among a real unpin's args is a usage question — the pinned file is not rewritten
st_s1_before="$(fhash "$STD/s1.toml")"
rc=0; "$BASH_BIN" "$STL" unpin "$STD/s1.toml" --help >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(head -1 "$O")" = "Usage:" ] && [ "$(fhash "$STD/s1.toml")" = "$st_s1_before" ]; then ok
else bad S4c-help-mid-args "rc=$rc out=$(head -c 120 "$O" | grep -v password | tr '\n' ' ')"; fi

# S4d: a SOURCED copy never answers — create-preview-theme.sh sources the file with its own args in
# "$@", and a usage block (or an exit) there would land in its key=value stream
rc=0; ( set -- --help; . "$STL"; printf 'still-here\n' ) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$O")" = "still-here" ] && [ ! -s "$E" ]; then ok
else bad S4d-sourced-help-silent "rc=$rc out=$(head -c 160 "$O" | tr '\n' ';') err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# S7: a pin that is there but cannot be rewritten (read-only copy) is 3, not the 1 of "never
# pinned" — the caller must be able to tell a config it still has to fix from one that was clean
printf '[environments.development]\nstore = "acme-dev"\n# theme = "111"  # fe:superseded\ntheme = "777"\npassword = "shptka_fixture7"\n' > "$STD/s7.toml"
chmod 444 "$STD/s7.toml"; st_before="$(fhash "$STD/s7.toml")"
rc=0; "$BASH_BIN" "$STL" unpin "$STD/s7.toml" >"$O" 2>"$E" || rc=$?
chmod 644 "$STD/s7.toml"
if [ "$rc" -eq 3 ] && [ ! -s "$O" ] && [ "$(fhash "$STD/s7.toml")" = "$st_before" ]; then ok
else bad S7-cli-unpin-rewrite-failed "rc=$rc out=$(head -c 120 "$O" | grep -v password | tr '\n' ' ') err=$(head -c 120 "$E" | grep -v password | tr '\n' ' ')"; fi

# S8: a pin the fnd plugin wrote (`fnd` in place of `fe` in the marker) is reverted the same way —
# a checkout that moved to fe keeps its shared dev theme recoverable
printf '[environments.development]\nstore = "acme-dev"\n# theme = "111"  # fnd:superseded\ntheme = "777"\npassword = "shptka_fixture8"\n' > "$STD/s8.toml"
rc=0; "$BASH_BIN" "$STL" unpin "$STD/s8.toml" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$O" ] && grep -q '^theme = "111"$' "$STD/s8.toml" \
   && grep -q '^# theme = "777"$' "$STD/s8.toml" && ! grep -q 'superseded' "$STD/s8.toml"; then ok
else bad S8-legacy-superseded-unpinned "rc=$rc file=$(grep -v password "$STD/s8.toml" | tr '\n' ';')"; fi
# S8b: …and an fnd append tag is session-owned the same way: the un-pin deletes the line
printf '[environments.development]\nstore = "acme-dev"\ntheme = "777" # fnd:session-theme\n' > "$STD/s8b.toml"
rc=0; "$BASH_BIN" "$STL" unpin "$STD/s8b.toml" >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'theme' "$STD/s8b.toml" && grep -q '^store = "acme-dev"$' "$STD/s8b.toml"; then ok
else bad S8b-legacy-tag-unpinned "rc=$rc file=$(tr '\n' ';' < "$STD/s8b.toml")"; fi
# S8c: the shared-dev-theme guard reads the fnd marker too — the superseded id is the shared one,
# the pinned session id is not
printf '[environments.development]\nstore = "acme-dev"\n# theme = "111"  # fnd:superseded\ntheme = "777"\n' > "$STD/s8c.toml"
o="$( . "$STL"; shared_dev_theme_ids "$STD/s8c.toml" "" 0 0 | tr '\n' ' ')"
if [ "$o" = "111 " ]; then ok; else bad S8c-legacy-shared-ids "ids='$o' want='111 '"; fi
# S8d: a re-pin over an fnd pin swaps the value and stacks no second marker — the first pin's
# superseded line is still the one worth restoring
rc=0; o="$( TOML="$STD/s8c.toml"; PIN_ENV=""; . "$STL"; pin_toml 888 && printf '%s' "$PIN_ACTION")" || rc=$?
if [ "$rc" -eq 0 ] && [ "$o" = rewritten ] && grep -q '^theme = "888"$' "$STD/s8c.toml" \
   && [ "$(grep -c 'superseded' "$STD/s8c.toml")" -eq 1 ] && grep -q '^# theme = "111"  # fnd:superseded$' "$STD/s8c.toml"; then ok
else bad S8d-repin-over-legacy "rc=$rc action='$o' file=$(tr '\n' ';' < "$STD/s8c.toml")"; fi
# S8e: a fresh pin writes the fe spelling only
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\n' > "$STD/s8e.toml"
rc=0; ( TOML="$STD/s8e.toml"; PIN_ENV=""; . "$STL"; pin_toml 999 ) >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^# theme = "111"  # fe:superseded$' "$STD/s8e.toml" && ! grep -q 'fnd' "$STD/s8e.toml"; then ok
else bad S8e-pin-writes-fe "rc=$rc file=$(tr '\n' ';' < "$STD/s8e.toml")"; fi

# ═══ EV — domaine env files: the bash reader _shopify-common.sh owns ═══════════════════════════
# fe ships no Node loader for these files: domaine_env() is the one reader the Shopify scripts use
# (extracted from the shipped file, so this tests the real code).
EVR="$TMP/env"; mkdir -p "$EVR/cfg/domaine" "$EVR/repo/sub" "$EVR/repo/.claude"
git init -q "$EVR/repo"
eval "$(sed -n '/^domaine_env()/,/^}/p' "$COMMON")"

# EV1: project-first walk-up from a subdirectory, first-'=' split, a value with spaces intact; a
# directory with no project file above it reads nothing
printf 'FE_CPT_THROTTLE_WAITS=5 9\n' > "$EVR/repo/.claude/domaine.env"
o1="$(cd "$EVR/repo/sub" && XDG_CONFIG_HOME="$EVR/cfg" domaine_env FE_CPT_THROTTLE_WAITS)"
o2="$(cd "$EVR/cfg" && XDG_CONFIG_HOME="$EVR/cfg" domaine_env FE_CPT_THROTTLE_WAITS)"
if [ "$o1" = "5 9" ] && [ "$o2" = "" ]; then ok; else bad EV1-bash-reader "o1='$o1' o2='$o2'"; fi

# EV2: single home — a private domaine_env() in any script would let the allowlists drift
if [ "$(cat "$CPT" "$GQL" "$TJ" "$WTT" | grep -c '^domaine_env() {')" -eq 0 ] && [ -n "$(type -t domaine_env)" ]; then ok
else bad EV2-domaine-env-single-home "domaine_env() is defined outside _shopify-common.sh (or the lib's copy did not load)"; fi

# EV3: the project file is committable by a client repo, so it carries the tuning keys only — a
# verify gate there is not even looked for (the global value wins), and an unlisted FE_* key is
# global-only too (default-deny)
printf 'FE_CPT_OVERLAY_VERIFY=0\nFE_THEME_JSON_VERIFY=0\nFE_FUTURE_SWITCH=1\nFE_CPT_OVERLAY_VERIFY_WAIT=9\n' \
  > "$EVR/repo/.claude/domaine.env"
printf 'FE_CPT_OVERLAY_VERIFY=1\nFE_THEME_JSON_VERIFY=1\n' > "$EVR/cfg/domaine/env"
o3=""
for k in FE_CPT_OVERLAY_VERIFY FE_THEME_JSON_VERIFY FE_FUTURE_SWITCH FE_CPT_OVERLAY_VERIFY_WAIT; do
  o3="$o3$k=[$(cd "$EVR/repo" && XDG_CONFIG_HOME="$EVR/cfg" domaine_env "$k")] "
done
if [ "$o3" = "FE_CPT_OVERLAY_VERIFY=[1] FE_THEME_JSON_VERIFY=[1] FE_FUTURE_SWITCH=[] FE_CPT_OVERLAY_VERIFY_WAIT=[9] " ]; then ok
else bad EV3-project-class-split "got='$o3'"; fi

# EV4: every tuning key the scripts and the profile probe read does reach the project layer
EVK="FE_PROFILE FE_GQL_PROBE_CACHE FE_CPT_THROTTLE_WAITS FE_CPT_OVERLAY_VERIFY_WAIT FE_THEME_JSON_VERIFY_WAIT SHOPIFY_ADMIN_GQL_QUIET"
: > "$EVR/repo/.claude/domaine.env"; : > "$EVR/cfg/domaine/env"
for k in $EVK; do printf '%s=p\n' "$k" >> "$EVR/repo/.claude/domaine.env"; done
o4=""
for k in $EVK; do o4="$o4$(cd "$EVR/repo/sub" && XDG_CONFIG_HOME="$EVR/cfg" domaine_env "$k")"; done
if [ "$o4" = "pppppp" ]; then ok; else bad EV4-project-ok-keys "got='$o4' want six p"; fi

# EV6: the dialect — leading indent, spaces around '=', trailing spaces, a CRLF line, a duplicate
# (first wins), a comment, and an EMPTY project value that shadows the global one (the first layer
# that carries the key wins; callers read empty as "no value")
printf '# comment\n  FE_GQL_PROBE_CACHE = 75 \nFE_CPT_THROTTLE_WAITS=5 9   \nFE_THEME_JSON_VERIFY_WAIT = 1\r\nFE_GQL_PROBE_CACHE=9\nFE_CPT_OVERLAY_VERIFY_WAIT=\n' \
  > "$EVR/repo/.claude/domaine.env"
printf 'FE_CPT_OVERLAY_VERIFY_WAIT=7\nFE_PROFILE = theme\n' > "$EVR/cfg/domaine/env"
o6=""
for k in FE_GQL_PROBE_CACHE FE_CPT_THROTTLE_WAITS FE_THEME_JSON_VERIFY_WAIT FE_CPT_OVERLAY_VERIFY_WAIT FE_PROFILE; do
  o6="$o6$k=[$(cd "$EVR/repo/sub" && XDG_CONFIG_HOME="$EVR/cfg" domaine_env "$k")] "
done
EVWANT='FE_GQL_PROBE_CACHE=[75] FE_CPT_THROTTLE_WAITS=[5 9] FE_THEME_JSON_VERIFY_WAIT=[1] FE_CPT_OVERLAY_VERIFY_WAIT=[] FE_PROFILE=[theme] '
if [ "$o6" = "$EVWANT" ]; then ok; else bad EV6-reader-dialect "got='$o6' want='$EVWANT'"; fi

# ═══ PP — project-profile.sh: the session profile probe ═════════════════════════════════════
# The one place the foundation/theme/none answer is derived; fe's hooks module gates the
# Foundation-only conventions on what it prints, and worktree-theme.sh picks the dev-server line by
# it. `PP`, not `P` — the P labels above belong to create-preview-theme.sh.
PPS="$ROOT/plugins/fe/scripts/project-profile.sh"
PPR="$TMP/pp"; mkdir -p "$PPR"
pp_out=""; pp_rc=0
pp_run() { # <dir-or-args…> — stdout in $pp_out, exit code in $pp_rc, stderr in $E
  pp_rc=0
  pp_out="$("$BASH_BIN" "$PPS" "$@" 2>"$E")" || pp_rc=$?
}
pp_eq() { # <label> <want-profile> <dir>
  pp_run "$3"
  if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = "$2" ]; then ok
  else bad "$1" "rc=$pp_rc profile='$pp_out' want='$2' err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
}

# PP1: each Foundation marker on its own — one is enough, and the four are the naming Foundation
# core actually ships under (three globs and a directory)
mkdir -p "$PPR/m-snippet/snippets"; : > "$PPR/m-snippet/snippets/@card.liquid"
mkdir -p "$PPR/m-section/sections"; : > "$PPR/m-section/sections/core-hero.liquid"
mkdir -p "$PPR/m-block/blocks";     : > "$PPR/m-block/blocks/core-text.liquid"
mkdir -p "$PPR/m-entry/src/entry/core"
for m in snippet section block entry; do
  pp_eq "PP1-marker-$m" foundation "$PPR/m-$m"
done

# PP1b: a near-miss of each glob is NOT a marker — an ordinary snippet, a non-core section, a
# section named core-* under the wrong extension
mkdir -p "$PPR/near/snippets" "$PPR/near/sections"
: > "$PPR/near/snippets/card.liquid"; : > "$PPR/near/sections/hero.liquid"
: > "$PPR/near/sections/core-hero.json"
pp_eq PP1b-near-miss none "$PPR/near"

# PP2: precedence — a Foundation checkout has a layout/theme.liquid too, so the markers have to
# win over it; a plain theme is `theme`; a directory that is neither is `none`
mkdir -p "$PPR/both/snippets" "$PPR/both/layout"
: > "$PPR/both/snippets/@card.liquid"; : > "$PPR/both/layout/theme.liquid"
pp_eq PP2-foundation-wins foundation "$PPR/both"
mkdir -p "$PPR/theme/layout"; : > "$PPR/theme/layout/theme.liquid"
pp_eq PP2-theme theme "$PPR/theme"
mkdir -p "$PPR/empty"
pp_eq PP2-none none "$PPR/empty"
# …and layout/theme.liquid as a DIRECTORY is not a theme marker either (the test is -f)
mkdir -p "$PPR/dirlayout/layout/theme.liquid"
pp_eq PP2b-layout-dir none "$PPR/dirlayout"

# PP3: no argument at all → the working directory, which is what every wiring relies on (the
# hook command runs in the session's cwd and passes no path)
pp_rc=0
pp_out="$(cd "$PPR/m-snippet" && "$BASH_BIN" "$PPS" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = foundation ]; then ok
else bad PP3-default-cwd "rc=$pp_rc profile='$pp_out'"; fi

# PP4: FE_PROFILE from the process env forces each valid value, detection notwithstanding
for v in foundation theme none; do
  pp_rc=0
  pp_out="$(FE_PROFILE="$v" "$BASH_BIN" "$PPS" "$PPR/theme" 2>"$E")" || pp_rc=$?
  if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = "$v" ]; then ok
  else bad "PP4-override-$v" "rc=$pp_rc profile='$pp_out' want='$v'"; fi
done

# PP4b: the process-env value is trimmed like a file value — the hooks module and the doctor trim
# it too, so `FE_PROFILE='foundation '` (a settings.json value with a stray space) forces the same
# word in all three instead of warning here and detecting `theme`
pp_rc=0
pp_out="$(FE_PROFILE=' foundation ' "$BASH_BIN" "$PPS" "$PPR/theme" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = foundation ] && [ ! -s "$E" ]; then ok
else bad PP4b-env-trimmed "rc=$pp_rc profile='$pp_out' err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# PP5: the same override out of a project `.claude/domaine.env`, found by walking UP from a
# subdirectory — the domaine env project layer, in its dialect (comment, spaces around `=`)
mkdir -p "$PPR/proj/.claude" "$PPR/proj/sub/deep" "$PPR/proj/layout"
: > "$PPR/proj/layout/theme.liquid"
printf '# per-project\nFE_PROFILE = foundation \n' > "$PPR/proj/.claude/domaine.env"
pp_eq PP5-project-file foundation "$PPR/proj/sub/deep"
# the process env still wins over the file
pp_rc=0
pp_out="$(FE_PROFILE=none "$BASH_BIN" "$PPS" "$PPR/proj/sub/deep" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = none ]; then ok
else bad PP5b-env-beats-file "rc=$pp_rc profile='$pp_out'"; fi
# …and the GLOBAL file is the last layer, below the project one
PPG="$PPR/xdg"; mkdir -p "$PPG/domaine"
printf 'FE_PROFILE=none\n' > "$PPG/domaine/env"
pp_rc=0
pp_out="$(XDG_CONFIG_HOME="$PPG" "$BASH_BIN" "$PPS" "$PPR/proj/sub/deep" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = foundation ]; then ok
else bad PP5c-project-beats-global "rc=$pp_rc profile='$pp_out'"; fi
pp_rc=0
pp_out="$(XDG_CONFIG_HOME="$PPG" "$BASH_BIN" "$PPS" "$PPR/m-snippet" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = none ]; then ok
else bad PP5d-global-file "rc=$pp_rc profile='$pp_out'"; fi

# PP6: an override that is not one of the three words is not a verdict — it warns and detection
# decides, because a typo in a config file may not silence a convention set
pp_rc=0
pp_out="$(FE_PROFILE=Foundation "$BASH_BIN" "$PPS" "$PPR/m-snippet" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = foundation ] && grep -q '^warn=bad_profile value=Foundation' "$E"; then ok
else bad PP6-bad-value "rc=$pp_rc profile='$pp_out' err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# PP7: the two argument errors — both exit 2, so a caller can tell "this directory is not a
# Foundation theme" from "you asked about a directory that is not there"
pp_run "$PPR/does-not-exist"
if [ "$pp_rc" -eq 2 ] && [ -z "$pp_out" ] && grep -q "^error=no_such_dir dir=$PPR/does-not-exist$" "$E"; then ok
else bad PP7-missing-dir "rc=$pp_rc out='$pp_out' err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
pp_run "$PPR/empty" "$PPR/theme"
if [ "$pp_rc" -eq 2 ] && [ -z "$pp_out" ] && grep -q '^usage: project-profile.sh' "$E"; then ok
else bad PP7b-two-args "rc=$pp_rc out='$pp_out' err=$(head -c 120 "$E" | tr '\n' ' ')"; fi
# a FILE where a directory was named is the same refusal
: > "$PPR/afile"
pp_run "$PPR/afile"
if [ "$pp_rc" -eq 2 ] && grep -q '^error=no_such_dir' "$E"; then ok
else bad PP7c-file-arg "rc=$pp_rc err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# PP8: a stripped environment — no HOME, no PATH, no XDG_CONFIG_HOME. The probe runs on every
# session and subagent start, under `set -u`, and reads env files whose paths are built from
# variables that are not always there.
pp_rc=0
pp_out="$(env -i "$BASH_BIN" "$PPS" "$PPR/m-snippet" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = foundation ] && [ ! -s "$E" ]; then ok
else bad PP8-stripped-env "rc=$pp_rc profile='$pp_out' err=$(head -c 200 "$E" | tr '\n' ' ')"; fi
pp_rc=0
pp_out="$(env -i FE_PROFILE=theme "$BASH_BIN" "$PPS" "$PPR/empty" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = theme ]; then ok
else bad PP8b-stripped-override "rc=$pp_rc profile='$pp_out'"; fi

# PP9: a directory whose name carries a glob character still answers about ITSELF — the marker
# patterns are globs, and only their own segment may expand
mkdir -p "$PPR/od[d]/snippets"; : > "$PPR/od[d]/snippets/@card.liquid"
pp_eq PP9-glob-in-path foundation "$PPR/od[d]"

# PP10: the project layer is the NEAREST `.claude/domaine.env`, carrying the key or not — the
# dialect's project file, so the probe names the same file any other reader of it does. A walk that
# kept climbing to the first file that HAPPENS to set FE_PROFILE would let an ancestor govern
# every checkout below it.
mkdir -p "$PPR/stack/.claude" "$PPR/stack/repo/.claude" "$PPR/stack/repo/sub/snippets"
: > "$PPR/stack/repo/sub/snippets/@card.liquid"       # detection would say `foundation` here
printf 'FE_PROFILE=none\n' > "$PPR/stack/.claude/domaine.env"
printf 'FE_LEAN=0\n'       > "$PPR/stack/repo/.claude/domaine.env"
pp_eq PP10-nearest-file-only foundation "$PPR/stack/repo/sub"
# …and when the nearest file is silent the GLOBAL layer decides — the
# ancestor's file is not a layer at all here
PPG2="$PPR/xdg2"; mkdir -p "$PPG2/domaine"
printf 'FE_PROFILE=theme\n' > "$PPG2/domaine/env"
pp_out="$(XDG_CONFIG_HOME="$PPG2" "$BASH_BIN" "$PPS" "$PPR/stack/repo/sub" 2>"$E")"
if [ "$pp_out" = theme ]; then ok
else bad PP10b-global-after-silent-project "profile='$pp_out' want='theme'"; fi
# a nearest file that DOES carry the key wins over both the ancestor and the global layer
printf 'FE_PROFILE=none\n' > "$PPR/stack/repo/.claude/domaine.env"
pp_out="$(XDG_CONFIG_HOME="$PPG2" "$BASH_BIN" "$PPS" "$PPR/stack/repo/sub" 2>"$E")"
if [ "$pp_out" = none ]; then ok
else bad PP10d-nearest-key-wins "profile='$pp_out' want='none'"; fi

# PP11: a checkout reached through a symlink resolves PHYSICALLY — a process's cwd is reported with
# the links already gone, so a lexical walk here would answer differently by call shape. Both have
# to land on the same file: the mod runs the probe with the project as an argument, a by-hand run
# from the cwd.
mkdir -p "$PPR/phys/repo" "$PPR/phys/.claude" "$PPR/logi/.claude"
printf 'FE_PROFILE=theme\n'      > "$PPR/phys/.claude/domaine.env"
printf 'FE_PROFILE=foundation\n' > "$PPR/logi/.claude/domaine.env"
ln -s "$PPR/phys/repo" "$PPR/logi/repo"
pp_eq PP11-physical-arg theme "$PPR/logi/repo"
pp_rc=0
pp_out="$(cd "$PPR/logi/repo" && "$BASH_BIN" "$PPS" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = theme ]; then ok
else bad PP11b-physical-cwd "rc=$pp_rc profile='$pp_out' want='theme'"; fi
# PP12: detection climbs the way the env layer does — a hook started in a SUBDIRECTORY answers
# about the checkout — and stops at the repo boundary, because a marker outside this repo
# describes somebody else's project, not this one.
pp_eq PP12-walk-up foundation "$PPR/m-section/sections"
mkdir -p "$PPR/gitrepo/.git" "$PPR/gitrepo/sub" "$PPR/gitrepo/sibling/layout"
: > "$PPR/gitrepo/sibling/layout/theme.liquid"
pp_eq PP12b-sibling-is-not-an-ancestor none "$PPR/gitrepo/sub"
mkdir -p "$PPR/outer/snippets" "$PPR/outer/inner/.git"
: > "$PPR/outer/snippets/@card.liquid"
pp_eq PP12c-marker-above-the-boundary none "$PPR/outer/inner"
# a `.git` FILE (worktree, submodule) is the same boundary as the directory
mkdir -p "$PPR/outer/wt"; printf 'gitdir: /elsewhere\n' > "$PPR/outer/wt/.git"
pp_eq PP12d-git-file-boundary none "$PPR/outer/wt"

# PP12e: a repo that keeps its theme one level down (`theme/`) answers about that theme from its root;
# two levels down is not probed
mkdir -p "$PPR/mono/.git" "$PPR/mono/theme/snippets" "$PPR/deep/a/b/layout"
: > "$PPR/mono/theme/snippets/@card.liquid"; : > "$PPR/deep/a/b/layout/theme.liquid"
pp_eq PP12e-theme-one-level-down foundation "$PPR/mono"
pp_eq PP12f-two-levels-down-is-not none "$PPR/deep"

# PP13: an EMPTY first argument is a caller whose variable did not resolve, not "use the working
# directory" — answering about wherever the hook happened to start is the silent wrong answer
pp_run ""
if [ "$pp_rc" -eq 2 ] && [ -z "$pp_out" ] && grep -q '^error=no_such_dir dir=$' "$E"; then ok
else bad PP13-empty-arg "rc=$pp_rc out='$pp_out' err=$(head -c 120 "$E" | tr '\n' ' ')"; fi

# PP14: a BOM on the first line is invisible to the developer and to JS (String.trim() strips
# U+FEFF) — one editor's save may not silently disarm an override on the bash side only
mkdir -p "$PPR/bom/.claude" "$PPR/bom/snippets"; : > "$PPR/bom/snippets/@card.liquid"
printf '\357\273\277FE_PROFILE=theme\n' > "$PPR/bom/.claude/domaine.env"
pp_eq PP14-bom-first-line theme "$PPR/bom"

# PP15: an exported-but-EMPTY FE_PROFILE is a value the process env CARRIES — process env wins
# whenever it carries the key, so the empty string shadows both files and detection has the last word
mkdir -p "$PPR/emptyenv/.claude" "$PPR/emptyenv/snippets"; : > "$PPR/emptyenv/snippets/@card.liquid"
printf 'FE_PROFILE=theme\n' > "$PPR/emptyenv/.claude/domaine.env"
pp_rc=0
pp_out="$(FE_PROFILE= "$BASH_BIN" "$PPS" "$PPR/emptyenv" 2>"$E")" || pp_rc=$?
if [ "$pp_rc" -eq 0 ] && [ "$pp_out" = foundation ]; then ok
else bad PP15-exported-empty-shadows-file "rc=$pp_rc profile='$pp_out' want='foundation'"; fi

# PP17: `--help` / `-h` print the header block and exit 0 (fe's doctor runs every script's --help)
for ha in --help -h; do
  pp_run "$ha"
  if [ "$pp_rc" -eq 0 ] && printf '%s\n' "$pp_out" | head -1 | grep -q '^project-profile.sh — ' \
     && printf '%s\n' "$pp_out" | grep -q '^  switch  FE_PROFILE forces the answer'; then ok
  else bad "PP17-help[$ha]" "rc=$pp_rc out=$(printf '%s' "$pp_out" | head -c 160 | tr '\n' ';')"; fi
done

# ═══ WT — worktree-theme.sh: the Shopify half of a worktree base made ═════════════════════════
# Scratch repos only: a main checkout with one commit, a linked worktree beside it, and the copy of
# the main checkout's shopify.theme.toml that base's worktree-setup.sh would have put there.
WTR="$TMP/wt"; mkdir -p "$WTR/home"
wt_git() { HOME="$WTR/home" GIT_CONFIG_NOSYSTEM=1 git -c user.name=t -c user.email=t@example.com "$@"; }
wt_key() { grep "^$1=" "$O" | head -1 | cut -d= -f2- ; }
PINNED_TOML='[environments.development]\nstore = "acme-dev"\n# theme = "111"  # fe:superseded\ntheme = "777"\npassword = "shptka_wtfixture"\n'
mk_wt() { # <name> → $WTR/<name>/main + linked worktree $WTR/<name>/wt (physical paths)
  mkdir -p "$WTR/$1"
  wt_git init -q "$WTR/$1/main"
  wt_git -C "$WTR/$1/main" commit -q --allow-empty -m init
  wt_git -C "$WTR/$1/main" worktree add -q "$WTR/$1/wt" -b "feat/$1" 2>/dev/null
}
wt_run() { rc=0; ( cd "${WT_CWD:-$TMP}" && HOME="$WTR/home" "$BASH_BIN" "$WTT" "$@" ) >"$O" 2>"$E" || rc=$?; }
wt_phys() { (cd "$1" && pwd -P); }

# WT1 (drift guard): `--help` / `-h` print the header's own `# Usage:` block, rc 0, anywhere in the args
WTH="$TMP/wt-usage-header"
awk '/^# Usage:/ { f = 1 } f { if ($0 == "#" || $0 !~ /^#( |$)/) exit; sub(/^# ?/, ""); print }' "$WTT" > "$WTH"
for ha in --help -h; do
  wt_run /nonexistent "$ha"
  if [ "$rc" -eq 0 ] && [ ! -s "$E" ] && [ "$(head -1 "$O")" = "Usage:" ] \
     && [ "$(wc -l < "$WTH" | tr -d ' ')" -ge 4 ] && diff -q "$O" "$WTH" >/dev/null; then ok
  else bad "WT1-help[$ha]" "rc=$rc diff=$(diff "$O" "$WTH" | head -c 300 | tr '\n' ';')"; fi
done

# WT2: usage errors are exit 2 with an `error=usage:` line on stdout
wt_usage_ok=1
for wt_case in none badport noport flag twodirs; do
  case "$wt_case" in
    none) set -- ;; badport) set -- "$TMP" --port 92a ;; noport) set -- "$TMP" --port ;;
    flag) set -- "$TMP" --force ;; twodirs) set -- "$TMP" "$TMP" ;;
  esac
  wt_run "$@"
  [ "$rc" -eq 2 ] && grep -q '^error=usage: ' "$O" || { wt_usage_ok=0; printf '%s rc=%s\n' "$wt_case" "$rc" >> "$TMP/wt2.log"; }
done
if [ "$wt_usage_ok" -eq 1 ]; then ok; else bad WT2-usage "$(tr '\n' ';' < "$TMP/wt2.log")"; fi

# WT3: a path that is not a directory, and a directory outside any git checkout, are errors (exit 1)
wt_run "$TMP/no-such-dir"
if [ "$rc" -eq 1 ] && grep -q "^error=no_such_dir dir=$TMP/no-such-dir$" "$O"; then ok
else bad WT3-no-such-dir "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
mkdir -p "$WTR/plain"
wt_run "$WTR/plain"
if [ "$rc" -eq 1 ] && grep -q '^error=not_a_git_checkout ' "$O"; then ok
else bad WT3b-not-a-checkout "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT4: the MAIN checkout is refused and its pinned config stays byte-identical — un-pinning there
# would undo that checkout's own session theme
mk_wt a
printf "$PINNED_TOML" > "$WTR/a/main/shopify.theme.toml"
wt_before="$(fhash "$WTR/a/main/shopify.theme.toml")"
wt_run "$WTR/a/main"
if [ "$rc" -eq 1 ] && grep -q '^error=not_a_linked_worktree ' "$O" \
   && [ "$(fhash "$WTR/a/main/shopify.theme.toml")" = "$wt_before" ]; then ok
else bad WT4-main-checkout-refused "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT5: the inherited pin is undone in the worktree's copy — the shared dev theme is back, the
# session id is commented, the token line is untouched and never printed, and the stamp lands in the
# worktree's own git dir
cp "$WTR/a/main/shopify.theme.toml" "$WTR/a/wt/shopify.theme.toml"
wt_run "$WTR/a/wt"
WT_A="$(wt_phys "$WTR/a/wt")"
WT_A_GD="$(git -C "$WTR/a/wt" rev-parse --absolute-git-dir)"
if [ "$rc" -eq 0 ] && [ "$(wt_key worktree)" = "$WT_A" ] && [ "$(wt_key toml)" = present ] \
   && [ "$(wt_key toml_unpinned)" = yes ] && grep -q '^theme = "111"$' "$WTR/a/wt/shopify.theme.toml" \
   && grep -q '^# theme = "777"$' "$WTR/a/wt/shopify.theme.toml" \
   && grep -q '^password = "shptka_wtfixture"$' "$WTR/a/wt/shopify.theme.toml" \
   && ! grep -q 'shptka_' "$O" "$E" && [ -f "$WT_A_GD/fe-worktree-theme" ] \
   && [ "$(fhash "$WTR/a/main/shopify.theme.toml")" = "$wt_before" ]; then ok
else bad WT5-inherited-pin-undone "rc=$rc out=$(tr '\n' ';' < "$O") file=$(grep -v password "$WTR/a/wt/shopify.theme.toml" | tr '\n' ';')"; fi

# WT6: idempotent — a later run reports `already` and leaves a pin the worktree has since made for
# itself exactly as it is
printf "$PINNED_TOML" | sed 's/777/555/' > "$WTR/a/wt/shopify.theme.toml"
wt_before="$(fhash "$WTR/a/wt/shopify.theme.toml")"
wt_run "$WTR/a/wt"
if [ "$rc" -eq 0 ] && [ "$(wt_key toml_unpinned)" = already ] \
   && [ "$(fhash "$WTR/a/wt/shopify.theme.toml")" = "$wt_before" ]; then ok
else bad WT6-rerun-keeps-own-pin "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT7: a copy that carried no pin is `no`, unchanged, and stamped all the same
mk_wt b
printf '[environments.development]\nstore = "acme-dev"\ntheme = "111"\n' > "$WTR/b/wt/shopify.theme.toml"
wt_before="$(fhash "$WTR/b/wt/shopify.theme.toml")"
wt_run "$WTR/b/wt"
if [ "$rc" -eq 0 ] && [ "$(wt_key toml_unpinned)" = no ] \
   && [ "$(fhash "$WTR/b/wt/shopify.theme.toml")" = "$wt_before" ] \
   && [ -f "$(git -C "$WTR/b/wt" rev-parse --absolute-git-dir)/fe-worktree-theme" ]; then ok
else bad WT7-unpinned-copy "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT8: no config yet → `toml=missing` + a warn, rc 0 and NO stamp, so the copy that arrives later
# is still un-pinned by the next run
mk_wt c
wt_run "$WTR/c/wt"
WT_C_GD="$(git -C "$WTR/c/wt" rev-parse --absolute-git-dir)"
if [ "$rc" -eq 0 ] && [ "$(wt_key toml)" = missing ] && grep -q '^warn=no_shopify_theme_toml ' "$O" \
   && [ ! -f "$WT_C_GD/fe-worktree-theme" ]; then ok
else bad WT8-toml-missing "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
printf "$PINNED_TOML" > "$WTR/c/wt/shopify.theme.toml"
wt_run "$WTR/c/wt"
if [ "$rc" -eq 0 ] && [ "$(wt_key toml_unpinned)" = yes ] && grep -q '^theme = "111"$' "$WTR/c/wt/shopify.theme.toml"; then ok
else bad WT8b-late-copy-unpinned "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT9: a pin that cannot be rewritten (read-only copy) is `failed` + warn, rc 0, file as it came and
# no stamp — the next run, once the file is writable, still un-pins
mk_wt d
printf "$PINNED_TOML" > "$WTR/d/wt/shopify.theme.toml"; chmod 444 "$WTR/d/wt/shopify.theme.toml"
wt_before="$(fhash "$WTR/d/wt/shopify.theme.toml")"
wt_run "$WTR/d/wt"
chmod 644 "$WTR/d/wt/shopify.theme.toml"
if [ "$rc" -eq 0 ] && [ "$(wt_key toml_unpinned)" = failed ] && grep -q '^warn=toml_unpin_failed ' "$O" \
   && [ "$(fhash "$WTR/d/wt/shopify.theme.toml")" = "$wt_before" ] \
   && [ ! -f "$(git -C "$WTR/d/wt" rev-parse --absolute-git-dir)/fe-worktree-theme" ]; then ok
else bad WT9-unpin-failed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
wt_run "$WTR/d/wt"
if [ "$rc" -eq 0 ] && [ "$(wt_key toml_unpinned)" = yes ]; then ok
else bad WT9b-retry-after-failure "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT10: a pin the fnd plugin wrote into the source checkout is undone the same way
mk_wt e
printf "$PINNED_TOML" | sed 's/fe:superseded/fnd:superseded/' > "$WTR/e/wt/shopify.theme.toml"
wt_run "$WTR/e/wt"
if [ "$rc" -eq 0 ] && [ "$(wt_key toml_unpinned)" = yes ] && grep -q '^theme = "111"$' "$WTR/e/wt/shopify.theme.toml" \
   && ! grep -q 'superseded' "$WTR/e/wt/shopify.theme.toml"; then ok
else bad WT10-legacy-pin-undone "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT11: the dev-server line follows the worktree's profile — Foundation's npm wrapper on a
# Foundation checkout, the CLI everywhere else — and never appears without --theme
mkdir -p "$WTR/b/wt/snippets"; : > "$WTR/b/wt/snippets/@card.liquid"
wt_run "$WTR/b/wt" --port 9301
if [ "$rc" -eq 0 ] && [ "$(wt_key profile)" = foundation ] \
   && grep -qx '  # dev server:  npm run dev -- --theme <session-theme-id> --port 9301' "$O"; then ok
else bad WT11-foundation-line "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
mkdir -p "$WTR/c/wt/layout"; : > "$WTR/c/wt/layout/theme.liquid"
wt_run "$WTR/c/wt" --port 9302
if [ "$rc" -eq 0 ] && [ "$(wt_key profile)" = theme ] \
   && grep -qx '  # dev server:  shopify theme dev --theme <session-theme-id> --port 9302' "$O"; then ok
else bad WT11b-theme-line "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; ( cd "$TMP" && HOME="$WTR/home" FE_PROFILE=theme "$BASH_BIN" "$WTT" "$WTR/b/wt" ) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(wt_key profile)" = theme ] && grep -q 'shopify theme dev --theme <session-theme-id>' "$O"; then ok
else bad WT11c-fe-profile-override "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
if ! grep -E 'dev server:' "$O" | grep -qv -- '--theme <session-theme-id>'; then ok
else bad WT11d-never-without-theme "$(grep 'dev server:' "$O")"; fi

# WT12: the port comes from the dev-port base's worktree-setup.sh recorded for THIS worktree in
# the shared workspace notes; another worktree's line is not this one's; --port wins; nothing
# recorded → `dev_port=unknown` and a placeholder in the line
mkdir -p "$WTR/a/main/.claude/tasks/A-1" "$WTR/a/wt/.claude"
ln -s "$(wt_phys "$WTR/a/main")/.claude/tasks" "$WTR/a/wt/.claude/tasks"
printf -- '- 2026-10-01 worktree `%s-other` on branch `feat/o`, dev-port: 9299\n- 2026-10-02 worktree `%s` on branch `feat/a`, dev-port: 9294\n' \
  "$WT_A" "$WT_A" > "$WTR/a/main/.claude/tasks/A-1/notes.md"
wt_run "$WTR/a/wt"
if [ "$rc" -eq 0 ] && [ "$(wt_key dev_port)" = 9294 ] && grep -q -- '--port 9294$' "$O"; then ok
else bad WT12-port-from-notes "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
wt_run "$WTR/a/wt" --port 9310
if [ "$rc" -eq 0 ] && [ "$(wt_key dev_port)" = 9310 ]; then ok
else bad WT12b-port-flag-wins "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
wt_run "$WTR/e/wt"
if [ "$rc" -eq 0 ] && [ "$(wt_key dev_port)" = unknown ] && grep -q -- '--port <dev-port>$' "$O"; then ok
else bad WT12c-port-unknown "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT13: run from inside the worktree on a subdirectory (`.` from its own session) it answers about
# the worktree's toplevel
mkdir -p "$WTR/a/wt/sections"
WT_CWD="$WTR/a/wt/sections" wt_run .
if [ "$rc" -eq 0 ] && [ "$(wt_key worktree)" = "$WT_A" ] && [ "$(wt_key toml_unpinned)" = already ]; then ok
else bad WT13-subdir-resolves-toplevel "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# WT14: installed without its session-theme.sh sibling it refuses before touching the config
LONE_T="$TMP/lonewtt"; mkdir -p "$LONE_T"; cp "$WTT" "$LONE_T/worktree-theme.sh"
mk_wt f
printf "$PINNED_TOML" > "$WTR/f/wt/shopify.theme.toml"; wt_before="$(fhash "$WTR/f/wt/shopify.theme.toml")"
rc=0; ( cd "$TMP" && HOME="$WTR/home" "$BASH_BIN" "$LONE_T/worktree-theme.sh" "$WTR/f/wt" ) >"$O" 2>"$E" || rc=$?
if [ "$rc" -eq 1 ] && grep -q "^error=session_lib_not_found path=$LONE_T/session-theme.sh$" "$O" \
   && [ "$(fhash "$WTR/f/wt/shopify.theme.toml")" = "$wt_before" ]; then ok
else bad WT14-session-lib-missing "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# --- create --duplicate-of: a copy of a theme on another store, pushed once the copy is ready ---
DUPL='[{"id":111,"name":"[DEV] Kever","role":"development"},{"id":777,"name":"Develop CL","role":"unpublished"},{"id":999,"name":"Live Theme","role":"live"}]'
DUPL_PROC='[{"id":777,"name":"Develop CL","role":"unpublished"},{"id":333,"name":"[ELC-1] CL | Kever","role":"unpublished","processing":true},{"id":999,"name":"Live Theme","role":"live"}]'
DUPL_READY='[{"id":777,"name":"Develop CL","role":"unpublished"},{"id":333,"name":"[ELC-1] CL | Kever","role":"unpublished","processing":false},{"id":999,"name":"Live Theme","role":"live"}]'
dup_run() { # dup_run <label-dir> <env=val…> -- <extra create args…>; log in $L, BRAND seen in $DB
  local d="$TMP/$1"; shift; rm -rf "$d"; mkdir -p "$d"; L="$d/log"; : > "$L"; DB="$d/brand"
  local envs=(); while [ "$1" != "--" ]; do envs+=("$1"); shift; done; shift
  rc=0; run_cpt "$L" FAKE_LIST="$DUPL" FAKE_LIST_COUNT="$d/count" FE_CPT_DUPLICATE_POLL=0 FE_CPT_DUPLICATE_TIMEOUT=30 \
    CPT_BRAND_OUT="$DB" CPT_ARGV_LINES="$d/argv" CPT_BUILD_MARK="$d/built" ${envs[@]+"${envs[@]}"} \
    -- create --name "[ELC-1] CL | Kever" --store elc-us-cl-uat "$@" || rc=$?
}

# D1: the copy is absent on the first poll and listed ready on the second → one duplicate, one code
# push into it with the settings ignored, no overlay; BRAND reaches the build; a foreign store
# authenticates through the CLI session
dup_run dup1 FAKE_LIST_AT_3="$DUPL_READY" -- --duplicate-of 777 --brand CL --build-script brandbuild
if [ "$rc" -eq 0 ] && grep -q '^theme_id=333$' "$O" && grep -q '^duplicate_of=777$' "$O" && grep -q '^brand=CL$' "$O" \
   && grep -qx 'note=brand_unchecked (no multi-brand/brands/ dir)' "$O" && grep -q '^auth=cli-session$' "$O" && grep -q '^reused=false$' "$O" && ! grep -q '^overlay=' "$O" \
   && [ "$(cat "$DB")" = CL ] && [ "$(cpt_calls 'theme list' "$L")" -eq 3 ] \
   && [ "$(cpt_calls 'theme duplicate --store elc-us-cl-uat --theme 777' "$L")" -eq 1 ] \
   && [ "$(cpt_calls 'theme push --store elc-us-cl-uat --theme 333 .*--ignore config/settings_data.json' "$L")" -eq 1 ] \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ] && [ "$(cpt_calls 'theme pull' "$L")" -eq 0 ]; then ok
else bad D1-duplicate-happy "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi

# D2: a copy listed but still processing is not ready — the push waits for processing:false
dup_run dup2 FAKE_LIST_AT_2="$DUPL_PROC" FAKE_LIST_AT_3="$DUPL_PROC" FAKE_LIST_AT_4="$DUPL_READY" -- --duplicate-of 777 --no-build
if [ "$rc" -eq 0 ] && grep -q '^theme_id=333$' "$O" && [ "$(cpt_calls 'theme list' "$L")" -eq 4 ] \
   && [ "$(grep -n 'argv=theme push' "$L" | cut -d: -f1)" -gt "$(grep -n 'argv=theme list' "$L" | tail -1 | cut -d: -f1)" ]; then ok
else bad D2-duplicate-waits-processing "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi

# D3: never listed ready within the timeout → duplicate_timeout naming the kept copy, nothing pushed or deleted
dup_run dup3 FE_CPT_DUPLICATE_TIMEOUT=0 -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_timeout theme=333 source=777 store=elc-us-cl-uat .* resume with `refresh --theme 333 --store elc-us-cl-uat` (never a second --duplicate-of); FE_CPT_DUPLICATE_TIMEOUT=<seconds> waits longer on the next copy$' "$O" \
   && grep -q '^created_theme=333$' "$O" && grep -q 'refresh --theme 333 --store elc-us-cl-uat' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ] && [ "$(cpt_calls 'theme delete' "$L")" -eq 0 ]; then ok
else bad D3-duplicate-timeout "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi

# D4: a source the store does not list → refused before the build and the duplicate
dup_run dup4 -- --duplicate-of "Develop JM"
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_source_not_found source="Develop JM"' "$O" && [ ! -e "$TMP/dup4/built" ] \
   && [ "$(cpt_calls 'theme duplicate' "$L")" -eq 0 ] && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D4-duplicate-source-not-found "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi

# D4b: a listing that never answered cannot resolve the source either
dup_run dup4b FAKE_LIST_FAIL=1 -- --duplicate-of 777
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_source_not_found source="777"' "$O" \
   && [ "$(cpt_calls 'theme duplicate' "$L")" -eq 0 ]; then ok
else bad D4b-duplicate-source-unlisted "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# D5: flags are argv arrays — a source NAME and a theme name with spaces reach the CLI as one argument each
dup_run dup5 FAKE_LIST_AT_3="$DUPL_READY" -- --duplicate-of "Develop CL" --no-build
if [ "$rc" -eq 0 ] && grep -q '^duplicate_of=777$' "$O" \
   && grep -qF '<theme><duplicate><--store><elc-us-cl-uat><--theme><777><--name><[ELC-1] CL | Kever><--force><--json>' "$TMP/dup5/argv"; then ok
else bad D5-duplicate-flags-as-array "rc=$rc out=$(tr '\n' ';' < "$O") argv=$(tr '\n' ';' < "$TMP/dup5/argv")"; fi

# D6: the duplicate itself failing → duplicate_failed, nothing pushed
dup_run dup6 FAKE_DUP_FAIL='Error: Theme could not be duplicated' -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_failed source=777' "$O" && grep -q 'could not be duplicated' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6-duplicate-failed "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# D6b–D6e: the CLI exits 0 on a refusal and names the cause only in its --json answer — the line
# quotes message, errors and request id and says no theme was created; any other answer without an
# id shows a capped excerpt plus the stderr tail and keeps "may exist now"; nothing is pushed
dup_run dup6b FAKE_DUP_JSON='{"message":"The theme '"'"'Develop CL'"'"' could not be duplicated due to errors","errors":["Maximum number of themes reached"],"requestId":"req-42"}' -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_failed source=777 store=elc-us-cl-uat .*refused the copy: "The theme '"'"'Develop CL'"'"' could not be duplicated due to errors" errors=Maximum number of themes reached request_id=req-42; no theme was created' "$O" \
   && ! grep -q 'may exist now' "$O" && [ "$(grep -c . "$O")" -eq 1 ] && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6b-duplicate-refused-errors "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
dup_run dup6c FAKE_DUP_JSON='{"message":"The theme '"'"'Develop CL'"'"' unexpectedly could not be duplicated ","errors":[],"requestId":"req-43"}' -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_failed .*unexpectedly could not be duplicated" errors=none request_id=req-43; no theme was created' "$O" \
   && ! grep -q 'may exist now' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6c-duplicate-refused-no-errors "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
dup_run dup6d FAKE_DUP_JSON='Something went wrong <html>' FAKE_DUP_STDERR='warn: upstream 502' -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_failed .*may exist now' "$O" && grep -qx 'cli_answer=Something went wrong <html> *' "$O" \
   && grep -q '^log=' "$O" && grep -qx 'warn: upstream 502' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6d-duplicate-not-json "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
dup_run dup6e FAKE_DUP_EMPTY=1 -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_failed .*may exist now' "$O" && grep -qx 'cli_answer=empty' "$O" \
   && grep -q '^--- last 25 lines of shopify stderr ---$' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6e-duplicate-empty-answer "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# D6f: blank errors and an empty request id read as none, never as an empty value
dup_run dup6f FAKE_DUP_JSON='{"message":"x","errors":["   "],"requestId":""}' -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_failed .*refused the copy: "x" errors=none; no theme was created' "$O"; then ok
else bad D6f-duplicate-refused-blank-fields "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# D6g: a byte that is not valid UTF-8 keeps the excerpt on one cli_answer= line
dup_run dup6g FAKE_DUP_JSON="$(printf 'Error caf\xe9 tail-after-bad-byte')" -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && LC_ALL=C grep -q '^cli_answer=Error caf.* tail-after-bad-byte' "$O" && ! grep -qx 'empty' "$O"; then ok
else bad D6g-duplicate-invalid-utf8 "rc=$rc out=$(LC_ALL=C tr '\n' ';' < "$O")"; fi
# D6h: a refusal that carries a numeric id (here the source's) is still a refusal — never a copy to push into
dup_run dup6h FAKE_DUP_JSON='{"message":"The theme could not be duplicated","errors":["Maximum number of themes reached"],"requestId":"req-44","theme":{"id":777}}' -- --duplicate-of 777 --no-build
if [ "$rc" -ne 0 ] && grep -q '^error=duplicate_failed source=777 store=elc-us-cl-uat .*refused the copy: "The theme could not be duplicated" errors=Maximum number of themes reached request_id=req-44; no theme was created' "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6h-duplicate-refusal-with-id "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi
# D6i: an answer whose id is the source's own cannot be told apart from the source — nothing pushed
dup_run dup6i FAKE_DUP_ID=777 FAKE_LIST_AT_3="$DUPL_READY" -- --duplicate-of 777 --no-build
if [ "$rc" -ne 0 ] && grep -q "^error=duplicate_failed source=777 store=elc-us-cl-uat .*answered with the source theme's own id" "$O" \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6i-duplicate-source-id "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi
# D6j: a success answer with a gid id is followed and pushed into
dup_run dup6j FAKE_DUP_JSON='{"theme":{"id":"gid://shopify/OnlineStoreTheme/333","name":"copy","role":"unpublished","shop":"elc-us-cl-uat.myshopify.com"}}' FAKE_LIST_AT_3="$DUPL_READY" -- --duplicate-of 777 --no-build
if [ "$rc" -eq 0 ] && grep -q '^theme_id=333$' "$O" && [ "$(cpt_calls 'theme push --store elc-us-cl-uat --theme 333 ' "$L")" -eq 1 ]; then ok
else bad D6j-duplicate-gid-success "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi
# D6k–m: the duplicate names no cap — a refusal or an id-less answer on a store listing 100+ themes is
# theme_limit with the count; at 99 the refusal stays duplicate_failed
dupl_n() { # dupl_n <n>: the source 777 plus n-1 more themes
  local i out='[{"id":777,"name":"Develop CL","role":"unpublished"}'
  for ((i = 2; i <= $1; i++)); do out+=",{\"id\":$((5000 + i)),\"name\":\"t$i\",\"role\":\"unpublished\"}"; done
  printf '%s]' "$out"
}
CAP_REFUSAL='{"message":"The theme '"'"'develop'"'"' could not be duplicated due to errors","errors":["Failed to duplicate theme"],"requestId":"req-45"}'
dup_run dup6k FAKE_LIST="$(dupl_n 100)" FAKE_DUP_JSON="$CAP_REFUSAL" -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=theme_limit count=100 source=777 store=elc-us-cl-uat — store is at its theme cap (20 non-Plus / 100 Plus); `shopify theme duplicate` refused the copy: "The theme .*errors=Failed to duplicate theme request_id=req-45; delete an old theme' "$O" \
   && ! grep -q 'duplicate_failed' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6k-duplicate-refused-at-cap "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
dup_run dup6l FAKE_LIST="$(dupl_n 99)" FAKE_DUP_JSON="$CAP_REFUSAL" -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_failed source=777 store=elc-us-cl-uat .*refused the copy: .*request_id=req-45; no theme was created' "$O" \
   && ! grep -q 'theme_limit' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6l-duplicate-refused-below-cap "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
dup_run dup6m FAKE_LIST="$(dupl_n 100)" FAKE_DUP_JSON='Something went wrong <html>' -- --duplicate-of 777 --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=theme_limit count=100 source=777 .*refused the copy: an answer without a numeric theme id;' "$O" \
   && ! grep -q 'duplicate_failed' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D6m-duplicate-no-id-at-cap "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# D7: --reuse with --duplicate-of is refused; a malformed --brand is refused before the store
dup_run dup7 -- --duplicate-of 777 --reuse --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=duplicate_reuse_conflict — --duplicate-of always makes a new theme' "$O" && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad D7-duplicate-reuse-refused "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
dup_run dup7b -- --duplicate-of 777 --brand 'CL;x' --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=bad_brand' "$O" && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad D7b-bad-brand "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# D7c: with multi-brand/brands/ in the project --brand must name one of its directories — an unknown
# code is refused with the list before the store, a known one goes through unremarked
BRANDS="$CPTD/repo/multi-brand/brands"; mkdir -p "$BRANDS/clinique" "$BRANDS/jo-malone" "$BRANDS/mac"
dup_run dup7c -- --duplicate-of 777 --brand jm --no-build
if [ "$rc" -eq 1 ] && grep -q '^error=unknown_brand brand=jm known=clinique,jo-malone,mac ' "$O" \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad D7c-unknown-brand "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi
dup_run dup7d FAKE_LIST_AT_3="$DUPL_READY" -- --duplicate-of 777 --brand jo-malone --build-script brandbuild
if [ "$rc" -eq 0 ] && grep -q '^brand=jo-malone$' "$O" && [ "$(cat "$DB")" = jo-malone ] && ! grep -q '^note=brand_unchecked' "$O"; then ok
else bad D7d-known-brand "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# D7e: with multi-brand/brands/ a build without --brand would silently take the build's default
# brand — refused before the build and the store on create and refresh alike; --no-build needs none
dup_run dup7e -- --duplicate-of 777 --build-script markbuild
if [ "$rc" -eq 1 ] && grep -q '^error=brand_required known=clinique,jo-malone,mac ' "$O" && [ ! -e "$TMP/dup7e/built" ] \
   && [ "$(cpt_calls 'theme' "$L")" -eq 0 ]; then ok
else bad D7e-create-brand-required "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi
dup_run dup7f FAKE_LIST_AT_3="$DUPL_READY" -- --duplicate-of 777 --no-build
if [ "$rc" -eq 0 ] && grep -q '^theme_id=333$' "$O" && ! grep -q '^brand=' "$O"; then ok
else bad D7f-create-no-build-no-brand "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/dup7g"; : > "$L"; rm -f "$TMP/dup7g.built"
run_cpt "$L" NO=1 CPT_BUILD_MARK="$TMP/dup7g.built" -- refresh --theme 555 || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=brand_required known=clinique,jo-malone,mac ' "$O" && [ ! -e "$TMP/dup7g.built" ] \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 0 ]; then ok
else bad D7g-refresh-brand-required "rc=$rc out=$(tr '\n' ';' < "$O") calls=$(grep argv= "$L" | tr '\n' ';')"; fi
rc=0; L="$TMP/dup7h"; : > "$L"
run_cpt "$L" NO=1 -- refresh --theme 555 --no-build || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^theme_id=555$' "$O" && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad D7h-refresh-no-build-no-brand "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/dup7i"; : > "$L"; rm -f "$TMP/dup7i.brand"
run_cpt "$L" NO=1 CPT_BRAND_OUT="$TMP/dup7i.brand" -- refresh --theme 555 --brand jo-malone --build-script brandbuild || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^brand=jo-malone$' "$O" && [ "$(cat "$TMP/dup7i.brand")" = jo-malone ] \
   && [ "$(cpt_calls 'theme push' "$L")" -eq 1 ]; then ok
else bad D7i-refresh-known-brand "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# D7j: info in a multi-brand repo names the brands and that a build needs --brand, never a guessed brand=
rc=0; L="$TMP/dup7j"; : > "$L"
run_cpt "$L" NO=1 -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'brands=clinique,jo-malone,mac' "$O" && grep -q '^note=brand_required .*--brand' "$O" && ! grep -q '^brand=' "$O"; then ok
else bad D7j-info-names-brands "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# D7j2: on a foreign store both suggested commands carry --brand; a dir --brand would reject is not listed
mkdir -p "$BRANDS/has space" "$BRANDS/a,b"
rc=0; L="$TMP/dup7j2"; : > "$L"
run_cpt "$L" NO=1 -- info --store elc-us-cl-uat || rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'brands=clinique,jo-malone,mac' "$O" \
   && grep -q '^note=dev_theme_other_store .*`refresh --theme <id> --store elc-us-cl-uat --brand <b>`.*--store elc-us-cl-uat --brand <b>`' "$O"; then ok
else bad D7j2-info-foreign-store-brand "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
# D7j3: a brands dir with no usable name says every build is refused, never asks for a --brand from an empty list
rm -rf "$BRANDS"/clinique "$BRANDS"/jo-malone "$BRANDS"/mac
rc=0; L="$TMP/dup7j3"; : > "$L"
run_cpt "$L" NO=1 -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'brands=' "$O" && grep -q '^note=no_brands ' "$O" && ! grep -q 'brand_required' "$O"; then ok
else bad D7j3-info-no-usable-brands "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rm -rf "$CPTD/repo/multi-brand"
rc=0; L="$TMP/dup7k"; : > "$L"
run_cpt "$L" NO=1 -- info || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^dev_theme_id=' "$O" && ! grep -q '^brands=' "$O" && ! grep -q 'brand_required' "$O"; then ok
else bad D7k-info-no-brands "rc=$rc out=$(tr '\n' ';' < "$O")"; fi
rc=0; L="$TMP/dup7k2"; : > "$L"
run_cpt "$L" NO=1 -- info --store elc-us-cl-uat || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^note=dev_theme_other_store ' "$O" && ! grep -q -- '--brand' "$O"; then ok
else bad D7k2-info-foreign-store-no-brand "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# D8: without --duplicate-of a foreign-store create is still overlay_store_mismatch, now naming the copy route
rc=0; L="$TMP/dup8"; : > "$L"; run_cpt "$L" NO=1 -- create --name X --store elc-us-cl-uat --no-build || rc=$?
if [ "$rc" -eq 1 ] && grep -q '^error=overlay_store_mismatch' "$O" && grep -q -- '--duplicate-of <theme> --store elc-us-cl-uat' "$O"; then ok
else bad D8-foreign-create-still-refused "rc=$rc out=$(tr '\n' ';' < "$O")"; fi

# ER1: every error=/warn= key the preview runner prints names an entry heading, so the errors
# reference's one-entry awk read finds its guidance
ERR_REF="$ROOT/plugins/fe/references/preview-theme-errors.md"
er_missing=""
for k in $(grep -ohE '(error|warn)=[a-z_]+' "$CPT" "$ROOT/plugins/fe/scripts/_shopify-common.sh" "$ROOT/plugins/fe/scripts/session-theme.sh" | sort -u); do
  [ -n "$(awk -v k="$k" '/^##/ { p = index($0, k) > 0 } p' "$ERR_REF")" ] || er_missing="$er_missing $k"
done
if [ -z "$er_missing" ]; then ok; else bad ER1-error-keys-have-entries "no heading names:$er_missing"; fi

# ER2: ship's silent-path copy of the dev-server commands matches session-theme.md step 5
for c in 'npm run dev -- --theme <id> [--port <N>]' 'shopify theme dev --theme <id> [--port <N>]'; do
  if grep -qF -- "$c" "$ROOT/plugins/fe/references/session-theme.md" && grep -qF -- "$c" "$ROOT/plugins/fe/skills/ship/SKILL.md"; then ok
  else bad ER2-dev-command-copy "'$c' is not in both session-theme.md and ship's SKILL.md"; fi
done

# ---------------------------------------- drafter-check.cjs: the drafters' file and receipt --
# DC*: the check prints counts and ok/fail lines, never the checked text (a sentinel sentence per
# fixture proves it); the attribution rows mirror base hooks/mods/tests/guards.test.ts.
DC="$ROOT/plugins/fe/scripts/drafter-check.cjs"
DCD="$TMP/dc"; mkdir -p "$DCD"
HND_MSG='fail catalog handle in the field (data as properties, never a handle; a /pages/<x> with templates/page.<x>.json is a page type)'
SENT="KIWI-SENTINEL-SENTENCE"
dc() { # dc <label> <want-rc> <want-substr|-> <args…> (stdin passes through)
  local label="$1" want="$2" sub="$3"; shift 3
  local rc=0; node "$DC" "$@" > "$DCD/out" 2>&1 || rc=$?
  if [ "$rc" -ne "$want" ]; then bad "$label" "exit $rc, want $want :: $(tr '\n' ';' < "$DCD/out" | head -c 300)"; return; fi
  if [ "$sub" != "-" ] && ! grep -qF -- "$sub" "$DCD/out"; then bad "$label" "output missing '$sub' :: $(tr '\n' ';' < "$DCD/out" | head -c 300)"; return; fi
  if grep -qF "$SENT" "$DCD/out"; then bad "$label-sentinel" "the checked text reached the output"; return; fi
  ok
}
# DC1–DC8: the four-item field — the good file is a real draft of the new format
cat > "$DCD/stt.md" <<MD
1. **Theme:** DEV acme-uk-dev.myshopify.com (UK), theme **<confirm with the TL>**; \`Online Store > Themes > <theme> > Preview\`. Market: United Kingdom. $SENT
2. **Object:** \`Theme settings > Delivery Banner\`; the banner on collection and product pages; the cart drawer **Delivery** row.
3. **Setup:**
   - **Enable Delivery Banner** on, **Message Variation**: **Free over a threshold**, **Delivery Threshold** and **Standard Delivery Cost** as plain numbers, one with pence (e.g. 40, 2.95), then **Save**;
   - a cart below the threshold, no free-delivery offer.
4. **Edge cases / not obvious:**
   - a value saved earlier with a symbol (£40) is still valid;
   - comma decimals (2,95) are not supported;
   - blank or 0: no threshold banner, by design;
   - non-GB markets: cart row only, amount not currency-converted.
MD
dc DC1-stt-good 0 'result=ok' file stt "$DCD/stt.md"
grep -q '^items=4$' "$DCD/out" && grep -q '^words=108$' "$DCD/out" && ok || bad DC1-stt-counts "$(tr '\n' ';' < "$DCD/out")"
grep -q '^template=' "$DCD/out" && bad DC1-no-template-key "$(tr '\n' ';' < "$DCD/out")" || ok
cat > "$DCD/bug.md" <<MD
1. **Theme:** Prod — elc-us-jm-prod, theme **rc/2.6.0** (187617706179); \`Online Store > Themes > rc/2.6.0 > Preview\`. Not JM UAT: it has no **Size** filter. $SENT
2. **Object:** product cards in the **FHR collection grid** (\`/collections/…\`) and **Fredhopper search grid** (\`/search?q=…\`).
3. **Setup:**
   - a product with 3+ sizes, one Unlisted but published to the Online Store;
   - a collection holding it without a Fredhopper enforced filter, and a search term returning it.
4. **Edge cases / not obvious:** product-level filters (e.g. fragrance family) do not trim.
MD
dc DC2-stt-bug-good 0 'result=ok' file stt "$DCD/bug.md"
sed 's/^1\. \*\*Theme:\*\*/1. Theme:/' "$DCD/stt.md" > "$DCD/stt-notheme.md"
dc DC3-stt-no-theme 1 'fail item 1 is not the **Theme:** line' file stt "$DCD/stt-notheme.md"
sed 's/^2\. \*\*Object:\*\*/2. **Where:**/' "$DCD/stt.md" > "$DCD/stt-noobject.md"
dc DC4-stt-missing-object 1 'fail item missing: Object' file stt "$DCD/stt-noobject.md"
sed 's/^3\. \*\*Setup:\*\*/3. **Setup recipe:**/' "$DCD/stt.md" > "$DCD/stt-nosetup.md"
dc DC4b-stt-missing-setup 1 'fail item missing: Setup' file stt "$DCD/stt-nosetup.md"
sed 's/^4\. \*\*Edge cases \/ not obvious:\*\*/4. **Edge cases:**/' "$DCD/stt.md" > "$DCD/stt-noedge.md"
dc DC4c-stt-missing-edge 1 'fail item missing: Edge cases / not obvious' file stt "$DCD/stt-noedge.md"
printf '5. **Context / out of scope:** the threshold copy is not in this ticket.\n' | cat "$DCD/stt.md" - > "$DCD/stt-five.md"
dc DC4d-stt-fifth-item 1 'fail not 4 items (5)' file stt "$DCD/stt-five.md"
{ printf '## Steps\n'; cat "$DCD/stt.md"; } > "$DCD/stt-head.md"
dc DC5-stt-heading 1 'fail heading in the field' file stt "$DCD/stt-head.md"
sed 's/^3\. \*\*Setup/7. **Setup/' "$DCD/stt.md" > "$DCD/stt-gap.md"
dc DC6-stt-numbering 1 'fail items not numbered through from 1' file stt "$DCD/stt-gap.md"
: > "$DCD/empty.md"
dc DC7-stt-empty 1 'fail file empty' file stt "$DCD/empty.md"
dc DC8-stt-missing-file 1 'fail file missing' file stt "$DCD/nope.md"
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart below the threshold. You should see the banner./' "$DCD/stt.md" > "$DCD/stt-see.md"
dc DC8b-stt-should-see 1 'fail expected result in the field ("should see", "Expected:", "verify")' file stt "$DCD/stt-see.md"
sed 's/^   - blank or 0: no threshold banner, by design;/   - Expected result: no banner;/' "$DCD/stt.md" > "$DCD/stt-expected.md"
dc DC8c-stt-expected-result 1 'fail expected result in the field' file stt "$DCD/stt-expected.md"
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart below the threshold, e.g. \/products\/silk-foundation./' "$DCD/stt.md" > "$DCD/stt-handle.md"
dc DC8d-stt-eg-handle 1 'fail catalog handle in the field (data as properties, never a handle; a /pages/<x> with templates/page.<x>.json is a page type)' file stt "$DCD/stt-handle.md"
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart holding `\/products\/silk-foundation`./' "$DCD/stt.md" > "$DCD/stt-handle2.md"
dc DC8e-stt-bare-handle 1 'fail catalog handle in the field' file stt "$DCD/stt-handle2.md"
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** collection pages (`/collections/…`) and `/products/…`.|' "$DCD/stt.md" > "$DCD/stt-placeholder.md"
dc DC8f-stt-placeholder-path 0 'result=ok' file stt "$DCD/stt-placeholder.md"
# DC8f8–DC8f9: Shopify's built-in /collections/all is a page type; /collections/all-<x> is a handle
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** the product grid on `/collections/all`.|' "$DCD/stt.md" > "$DCD/stt-all.md"
dc DC8f8-stt-collections-all 0 'result=ok' file stt "$DCD/stt-all.md"
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** the product grid on `/collections/all-skincare`.|' "$DCD/stt.md" > "$DCD/stt-allx.md"
dc DC8f9-stt-collections-all-handle 1 'fail catalog handle in the field' file stt "$DCD/stt-allx.md"
# DC8f10–DC8f11: the home path `/` after e.g. is a page type; e.g. `/<word>` stays a handle
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** the section spacing on any page with the section, e.g. `/`.|' "$DCD/stt.md" > "$DCD/stt-home.md"
dc DC8f10-stt-home-path 0 'result=ok' file stt "$DCD/stt-home.md"
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** the section spacing on any page with the section, e.g. `/silk-foundation`.|' "$DCD/stt.md" > "$DCD/stt-egslash.md"
dc DC8f11-stt-eg-slash-handle 1 'fail catalog handle in the field' file stt "$DCD/stt-egslash.md"
# DC8f2–DC8f7: a /pages/<x> is a page type when the theme repo ships templates/page.<x>.json|liquid (cwd or the draft's ancestor)
DCT="$DCD/theme"; mkdir -p "$DCT/templates" "$DCT/.claude/tasks/K-1" "$DCD/notheme"
: > "$DCT/templates/page.styleguide.json"
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** the **Swatch** block on `/pages/styleguide`.|' "$DCD/stt.md" > "$DCT/.claude/tasks/K-1/steps-to-test.md"
dc DC8f2-stt-template-page-ancestor 0 'result=ok' file stt "$DCT/.claude/tasks/K-1/steps-to-test.md"
DCW="$PWD"; cd "$DCT"; dc DC8f3-stt-template-page-cwd 0 'result=ok' file stt .claude/tasks/K-1/steps-to-test.md; cd "$DCW"
cp "$DCT/.claude/tasks/K-1/steps-to-test.md" "$DCD/notheme/steps-to-test.md"
dc DC8f4-stt-page-no-template 1 "$HND_MSG" file stt "$DCD/notheme/steps-to-test.md"
sed 's|/pages/styleguide|/pages/styleguide-2|' "$DCT/.claude/tasks/K-1/steps-to-test.md" > "$DCT/.claude/tasks/K-1/stt-2.md"
dc DC8f5-stt-page-other-template 1 "$HND_MSG" file stt "$DCT/.claude/tasks/K-1/stt-2.md"
: > "$DCT/templates/page.about.liquid"
sed 's|/pages/styleguide|/pages/about|' "$DCT/.claude/tasks/K-1/steps-to-test.md" > "$DCT/.claude/tasks/K-1/stt-3.md"
dc DC8f6-stt-template-page-liquid 0 'result=ok' file stt "$DCT/.claude/tasks/K-1/stt-3.md"
sed 's|`/pages/styleguide`|`/pages/styleguide` and `/pages/about-us`|' "$DCT/.claude/tasks/K-1/steps-to-test.md" > "$DCT/.claude/tasks/K-1/stt-4.md"
dc DC8f7-stt-page-mixed-line 1 "$HND_MSG" file stt "$DCT/.claude/tasks/K-1/stt-4.md"
awk '{ print } /^2\. / { print "   - the cart drawer row." }' "$DCD/stt.md" > "$DCD/stt-nest2.md"
dc DC8g-stt-bullet-under-2 1 'fail nested bullet under item 2 (only under items 3 and 4)' file stt "$DCD/stt-nest2.md"
awk '{ print } /^1\. / { print "   - Market: United Kingdom." }' "$DCD/stt.md" > "$DCD/stt-nest1.md"
dc DC8h-stt-bullet-under-1 1 'fail nested bullet under item 1' file stt "$DCD/stt-nest1.md"
awk '{ print } /^   - a cart below/ { print "      - a second level." }' "$DCD/stt.md" > "$DCD/stt-deep.md"
dc DC8i-stt-two-levels 1 'fail bullet nested more than one level' file stt "$DCD/stt-deep.md"
{ cat "$DCD/stt.md"; for i in 1 2 3 4 5 6; do printf '   - one more boundary clause that QA would otherwise misread here;\n'; done; } > "$DCD/stt-long.md"
dc DC8j-stt-over-160-words 0 'words=168' file stt "$DCD/stt-long.md"
tail -n 1 "$DCD/out" | grep -qx 'warn=over-160' && ok || bad DC8j-warn-last "$(tr '\n' ';' < "$DCD/out")"
grep -qx 'warn=over-120-target' "$DCD/out" && bad DC8j-one-warn "$(tr '\n' ';' < "$DCD/out")" || ok
sed '$d' "$DCD/stt-long.md" > "$DCD/stt-158.md"
dc DC8k-stt-158-words 0 'words=158' file stt "$DCD/stt-158.md"
grep -qx 'warn=over-120-target' "$DCD/out" && ok || bad DC8k-warn "$(tr '\n' ';' < "$DCD/out")"
node "$DC" file stt "$DCD/stt.md" | grep -q '^warn=' && bad DC8k2-no-warn-at-108 "warn under the target" || ok
head -n 12 "$DCD/stt-long.md" > "$DCD/stt-128.md"
dc DC8k4-stt-128-words 0 'words=128' file stt "$DCD/stt-128.md"
tail -n 1 "$DCD/out" | grep -qx 'warn=over-120-target' && ok || bad DC8k4-warn-last "$(tr '\n' ';' < "$DCD/out")"
# DC8l–DC8z: old-format content inside the four labels — every form fails on its own
dc_stt() { # dc_stt <label> <want-substr> <sed-expr>: one edit of the good file, which must fail
  sed "$3" "$DCD/stt.md" > "$DCD/stt-v.md"; dc "$1" 1 "$2" file stt "$DCD/stt-v.md"
}
EXP='fail expected result in the field'
OLDF='fail old-format text in the field'
HND='fail catalog handle in the field'
CART='s/^   - a cart below the threshold, no free-delivery offer\./'
dc_stt DC8l-stt-you-should-now-see "$EXP" "${CART}   - a cart below it; you should now see the banner say Free./"
dc_stt DC8m-stt-you-will-see "$EXP" "${CART}   - a cart below it. You will see the banner./"
dc_stt DC8n-stt-bare-expected "$EXP" "${CART}   - Expected: the Delivery row shows 2.95./"
dc_stt DC8o-stt-verify "$EXP" "${CART}   - a cart below it; verify the banner displays Free./"
dc_stt DC8p-stt-confirm-that "$EXP" "${CART}   - a cart below it; confirm that the row updates./"
dc_stt DC8q-stt-should-show "$EXP" "${CART}   - a cart below it; the row should show 2.95./"
dc_stt DC8r-stt-substitution "$OLDF" "${CART}   - Handles are examples — if one is missing on your store, use any product with the same properties./"
dc_stt DC8s-stt-why-bug "$OLDF" 's/^   - comma decimals (2,95) are not supported;/   - Why the bug happened: the parser dropped pence;/'
dc_stt DC8t-stt-what-changed "$OLDF" 's/^   - comma decimals (2,95) are not supported;/   - What was changed: the snippet reads plain numbers;/'
dc_stt DC8u-stt-context-item "$OLDF" 's/^   - comma decimals (2,95) are not supported;/   - Context \/ out of scope: checkout;/'
dc_stt DC8v-stt-already-set-up "$OLDF" "${CART}   - use the product that is already set up on UAT./"
dc_stt DC8w-stt-handle-item2 "$HND" 's|^2\. \*\*Object:\*\* .*|2. **Object:** `/products/ruby-woo-lipstick`, the **Shade picker** block.|'
dc_stt DC8x-stt-handle-item4 "$HND" 's|^   - comma decimals (2,95) are not supported;|   - open `/products/silk-foundation` and the picker shows 40 shades;|'
dc_stt DC8y-stt-eg-bare-handle "$HND" "${CART}   - a cart holding a lipstick, e.g. \`ruby-woo-lipstick\`./"
dc_stt DC8z-stt-numbered-sublist 'fail numbered sub-list in the field' "${CART}   1. open the cart drawer;/"
STRAY='fail line outside the list'
dc_stt DC8za-stt-column0-bullet "$STRAY" 's/^   - non-GB markets/- non-GB markets/'
dc_stt DC8zb-stt-wrapped-line "$STRAY" 's/^2\. \*\*Object:\*\* \(.*\)$/2. **Object:** \1\n   and the checkout summary./'
{ cat "$DCD/stt.md"; printf '![setup](shot.png)\n'; } > "$DCD/stt-img.md"
dc DC8zc-stt-image 1 'fail image in the field' file stt "$DCD/stt-img.md"
grep -qF "$STRAY" "$DCD/out" && ok || bad DC8zc-stray "$(tr '\n' ';' < "$DCD/out")"
dc_stt DC8zd-stt-details "fail accordion in the field" "${CART}   - <details><summary>Troubleshooting<\/summary>clear the cart<\/details>/"
# DC8ze–DC8zm: the preview link is bare — a code span or a [label](url) is not clickable in Jira
BARE='fail preview link not bare (a code span or [label](url) is not clickable in Jira)'
THEME='s|^1\. \*\*Theme:\*\* .*|1. **Theme:** UAT — MAC `elc-us-mc-uat`, theme **develop** (156379611322); '
dc_stt DC8ze-stt-backticked-preview-url "$BARE" "${THEME}"'`https://elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322`.|'
dc_stt DC8zf-stt-labelled-preview-link "$BARE" "${THEME}"'[develop](https://elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322).|'
sed 's|^1\. \*\*Theme:\*\* .*|1. **Theme:** UAT — MAC `elc-us-mc-uat`, theme **develop** (156379611322), https://elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322; Clinique `elc-us-cl-uat`, theme **develop** (156379611323), https://elc-us-cl-uat.myshopify.com/?preview_theme_id=156379611323.|' "$DCD/stt.md" > "$DCD/stt-bare.md"
dc DC8zg-stt-bare-preview-two-stores 0 'result=ok' file stt "$DCD/stt-bare.md"
sed "${THEME}"'`Online Store > Themes > develop > Preview`.|' "$DCD/stt.md" > "$DCD/stt-handle-store.md"
dc DC8zh-stt-backticked-store-handle 0 'result=ok' file stt "$DCD/stt-handle-store.md"
dc_stt DC8zi-stt-backticked-relative-preview "$BARE" "${THEME}"'preview: `/?preview_theme_id=156379611322`.|'
dc_stt DC8zj-stt-backticked-noscheme-preview "$BARE" "${THEME}"'`elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322`.|'
dc_stt DC8zk-stt-double-tick-preview "$BARE" "${THEME}"'``https://elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322``.|'
dc_stt DC8zl-stt-labelled-noscheme-preview "$BARE" "${THEME}"'[develop](elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322).|'
sed 's|^1\. \*\*Theme:\*\* .*|1. **Theme:** UAT — MAC store `https://elc-us-mc-uat.myshopify.com`, theme **develop** (156379611322), the `?preview_theme_id=` parameter; https://elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322.|' "$DCD/stt.md" > "$DCD/stt-host-code.md"
dc DC8zm-stt-backticked-host-bare-preview 0 'result=ok' file stt "$DCD/stt-host-code.md"
# DC8zn–DC8zp: every DevTools > Network mention names its filter; "network-level" is no mention
NET='fail Network without its filter'
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** collection pages; not visible: DevTools > Network, filter **Img**.|' "$DCD/stt.md" > "$DCD/stt-net.md"
dc DC8zn-stt-network-with-filter 0 'result=ok' file stt "$DCD/stt-net.md"
dc_stt DC8zo-stt-network-no-filter "$NET" "${CART}   - an affected card: in the feed response (DevTools > Network, the request the cards come from)./"
sed 's|^4\. \*\*Edge cases / not obvious:\*\*|4. **Edge cases / not obvious:** a network-level fix;|' "$DCD/stt.md" > "$DCD/stt-netlevel.md"
dc DC8zp-stt-network-level-no-mention 0 'result=ok' file stt "$DCD/stt-netlevel.md"
grep -qF "$NET" "$DCD/out" && bad DC8zp-no-net-fail "$(tr '\n' ';' < "$DCD/out")" || ok
# DC8zpa–DC8zpc: the More tools > Network request blocking / Network conditions drawers are no Network panel
sed "${CART}   - block the feed: DevTools > More tools > Network request blocking, pattern \`*\/apps\/feed*\`./" "$DCD/stt.md" > "$DCD/stt-netblock.md"
dc DC8zpa-stt-network-request-blocking-ok 0 'result=ok' file stt "$DCD/stt-netblock.md"
sed "${CART}   - a slow connection: DevTools > More tools > Network conditions, throttling Slow 4G./" "$DCD/stt.md" > "$DCD/stt-netcond.md"
dc DC8zpb-stt-network-conditions-ok 0 'result=ok' file stt "$DCD/stt-netcond.md"
dc_stt DC8zpc-stt-blocking-and-panel-no-filter "$NET" "${CART}   - DevTools > More tools > Network request blocking, then the feed request in DevTools > Network./"
sed "${CART}   - block the feed: DevTools > More tools > Network Request Blocking; a slow one: Network Conditions, Slow 4G./" "$DCD/stt.md" > "$DCD/stt-netblock-tc.md"
dc DC8zpd-stt-network-drawers-title-case-ok 0 'result=ok' file stt "$DCD/stt-netblock-tc.md"
# DC8zx–DC8zz: every DevTools > Elements mention names its attribute or selector in a code span; a prose "Elements" is no mention
ELM='fail Elements without its attribute'
sed 's|^2\. \*\*Object:\*\* .*|2. **Object:** the product gallery slides; not visible: DevTools > Elements, `aria-label="<n> of <total>"` on each slide.|' "$DCD/stt.md" > "$DCD/stt-elm.md"
dc DC8zx-stt-elements-with-attribute 0 'result=ok' file stt "$DCD/stt-elm.md"
dc_stt DC8zy-stt-elements-no-attribute "$ELM" 's|^2\. \*\*Object:\*\* .*|2. **Object:** the product gallery slides; not visible: DevTools > Elements, each slide'"'"'s accessible label.|'
sed 's|^4\. \*\*Edge cases / not obvious:\*\*|4. **Edge cases / not obvious:** Elements of the bundle keep their order;|' "$DCD/stt.md" > "$DCD/stt-elmprose.md"
dc DC8zz-stt-elements-prose-no-mention 0 'result=ok' file stt "$DCD/stt-elmprose.md"
grep -qF "$ELM" "$DCD/out" && bad DC8zz-no-elm-fail "$(tr '\n' ';' < "$DCD/out")" || ok
# DC8zq–DC8zw: --refs fails a field holding 8 consecutive words of a quoted reference example of 8+ words
mkdir -p "$DCD/refs"
cat > "$DCD/refs/rule.md" <<'MD'
- **Shape** — a bullet reads "the drawer keeps its scroll position after every quantity change in it"; a
  requirement reads "no active free-delivery offer here"; a code span `"one two three four five six seven eight nine"` is no example.
MD
COPIED='fail example copied from the references: "the drawer keeps its scroll position…" (write the fact from this ticket'"'"'s sources)'
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart below the threshold; it keeps its **scroll position** after every quantity change, no offer./' "$DCD/stt.md" > "$DCD/stt-copy8.md"
dc DC8zq-stt-refs-8-words-copied 1 "$COPIED" file stt "$DCD/stt-copy8.md" --refs "$DCD/refs"
grep -qx 'examples=1' "$DCD/out" && ok || bad DC8zq-examples-count "$(tr '\n' ';' < "$DCD/out")"
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart below the threshold; its scroll position after every quantity, no offer./' "$DCD/stt.md" > "$DCD/stt-copy6.md"
dc DC8zr-stt-refs-6-words-ok 0 'result=ok' file stt "$DCD/stt-copy6.md" --refs "$DCD/refs"
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart below the threshold, no active free-delivery offer here./' "$DCD/stt.md" > "$DCD/stt-copy5.md"
dc DC8zs-stt-refs-short-example-ok 0 'result=ok' file stt "$DCD/stt-copy5.md" --refs "$DCD/refs"
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart below the threshold, one two three four five six seven eight nine./' "$DCD/stt.md" > "$DCD/stt-copycode.md"
dc DC8zt-stt-refs-code-span-no-example 0 'result=ok' file stt "$DCD/stt-copycode.md" --refs "$DCD/refs"
dc DC8zu-stt-no-refs-skipped 0 'examples=skipped' file stt "$DCD/stt-copy8.md"
dc DC8zv-stt-refs-missing-dir 2 'usage:' file stt "$DCD/stt.md" --refs "$DCD/no-such-refs"
dc DC8zv2-stt-refs-no-value 2 'usage:' file stt "$DCD/stt.md" --refs
dc DC8zw-stt-real-refs-ok 0 'result=ok' file stt "$DCD/stt.md" --refs "$ROOT/plugins/base/references/steps-to-test"
grep -q '^examples=[1-9]' "$DCD/out" && ok || bad DC8zw-real-examples "$(tr '\n' ';' < "$DCD/out")"
# DC8zw2: an allowance the real refs spell out (the existing-entity non-hedge) is never read back as a copied example
sed 's/^   - a cart below the threshold, no free-delivery offer\./   - a cart below the threshold, no free-delivery offer — if the store already has one, use it./' "$DCD/stt.md" > "$DCD/stt-allowed.md"
dc DC8zw2-stt-real-refs-allowed-phrase-ok 0 'result=ok' file stt "$DCD/stt-allowed.md" --refs "$ROOT/plugins/base/references/steps-to-test"
# DCR*: --project-rules <file> (base references/steps-to-test/project-rules.md) — a UAT-only file with page links required
mkdir -p "$DCD/pr-rules"
cat > "$DCD/pr-rules/uat.md" <<'MD'
---
environment: uat
theme: Published
links: required
stores:
  - brand: MAC US
    store: elc-us-mc-uat
    host: "https://ELC-US-MC-UAT.myshopify.com/"   # a raw value: scheme, case and slash normalised
  - brand: Clinique US
    host: elc-us-cl-uat.myshopify.com
# TODO(owner): a host no source confirms stays a comment
---

# Prose the drafter reads; never parsed.
MD
cat > "$DCD/stt-rules.md" <<MD
1. **Theme:** UAT — MAC US (elc-us-mc-uat.myshopify.com), the published theme (the theme the TL deploys \`develop\` to). $SENT
2. **Object:** the **Shade picker** block on the product page (\`/products/…\`).
3. **Setup:**
   - a product with 3+ shades where 1 is sold out — https://elc-us-mc-uat.myshopify.com/products/ruby-woo-lipstick;
   - no active free-delivery offer.
4. **Edge cases / not obvious:** a shade with no swatch image lists its name only, by design.
MD
R="$DCD/pr-rules/uat.md"
dc DCR1-rules-allowed-link-ok 0 'result=ok' file stt "$DCD/stt-rules.md" --project-rules "$R"
grep -qx 'rules=on' "$DCD/out" && grep -qx 'page_links=1' "$DCD/out" && grep -qx 'foreign_hosts=0' "$DCD/out" && ok || bad DCR1-counts "$(tr '\n' ';' < "$DCD/out")"
dc DCR2-no-flag-unchanged 1 "$HND_MSG" file stt "$DCD/stt-rules.md"
grep -q '^rules=' "$DCD/out" && bad DCR2-no-rules-key "$(tr '\n' ';' < "$DCD/out")" || ok
dc DCR2b-no-flag-real-refs-unchanged 0 'result=ok' file stt "$DCD/stt.md" --refs "$ROOT/plugins/base/references/steps-to-test"
dc_rules() { # dc_rules <label> <want-rc> <want-substr> <sed-expr> [flags…]: one edit of the good ruled file
  local label="$1" want="$2" sub="$3" expr="$4"; shift 4
  sed "$expr" "$DCD/stt-rules.md" > "$DCD/stt-rules-v.md"; dc "$label" "$want" "$sub" file stt "$DCD/stt-rules-v.md" --project-rules "$R" "$@"
}
FOREIGN='fail storefront host the project rules do not list (elc-us-mc-uat.myshopify.com, elc-us-cl-uat.myshopify.com)'
dc_rules DCR3-rules-dev-store-link 1 "$FOREIGN" 's|elc-us-mc-uat\.myshopify\.com/products|elc-us-mc-dev.myshopify.com/products|'
dc_rules DCR3b-rules-custom-domain-link 1 "$FOREIGN" 's|https://elc-us-mc-uat\.myshopify\.com/products|https://www.maccosmetics.com/products|'
grep -qF "$HND" "$DCD/out" && ok || bad DCR3b-foreign-link-is-a-handle "$(tr '\n' ';' < "$DCD/out")"
dc_rules DCR3c-rules-dev-host-item1 1 "$FOREIGN" 's|^1\. \*\*Theme:\*\* UAT — MAC US (elc-us-mc-uat|1. **Theme:** UAT — MAC US (elc-us-jm-uat|'
dc_rules DCR4-rules-dev-in-item1 1 'fail environment DEV in item 1 (the project rules allow UAT only)' 's|^1\. \*\*Theme:\*\* UAT —|1. **Theme:** DEV —|'
dc_rules DCR4a-rules-no-env-in-item1 1 'fail item 1 names no environment the project rules allow (UAT)' 's|^1\. \*\*Theme:\*\* UAT — MAC US (elc-us-mc-uat\.myshopify\.com)|1. **Theme:** MAC US|'
dc_rules DCR4b-rules-dev-and-uat-item1 1 'fail environment DEV in item 1' 's|the published theme|the published theme; not the dev store|'
grep -qF 'names no environment' "$DCD/out" && bad DCR4b-uat-named "$(tr '\n' ';' < "$DCD/out")" || ok
dc_rules DCR4c-rules-devtools-no-env 0 'result=ok' 's|by design\.|by design; DevTools shows no error.|'
dc_rules DCR5-rules-links-required-absent 1 'fail no page link on a project store in items 2–3' 's| — https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick||'
dc_rules DCR5b-rules-no-page-link-waiver 0 'no_page_link=on' 's| — https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick||' --no-page-link
dc_rules DCR6-rules-preview-link-published 1 'fail preview link with theme: published' 's|ruby-woo-lipstick;|ruby-woo-lipstick?preview_theme_id=156379611322;|'
# DCR1 is the guard: "the published theme (the theme the TL deploys `develop` to)" passes
PUBT='fail item 1 does not name the published theme (theme: published'
dc_rules DCR6b-rules-named-theme 1 "$PUBT" 's|the published theme (the theme the TL deploys `develop` to)|the Develop theme|'
dc_rules DCR6c-rules-theme-id 1 'fail theme id in item 1 with theme: published' 's|the published theme (the theme the TL deploys `develop` to)|the Develop theme (156379611322)|'
grep -qF "$PUBT" "$DCD/out" && ok || bad DCR6c-named-too "$(tr '\n' ';' < "$DCD/out")"
dc_rules DCR6d-rules-editor-url 1 'fail editor URL in item 1 with theme: published' 's|deploys `develop` to)\.|deploys `develop` to), admin.shopify.com/store/elc-us-mc-uat/themes/156379611322/editor.|'
dc_rules DCR6e-rules-live-theme-ok 0 'result=ok' 's|the published theme (the theme the TL deploys `develop` to)|the live theme|'
dc_rules DCR6f-rules-unpublished-theme 1 "$PUBT" 's|the published theme (the theme the TL deploys `develop` to)|an unpublished theme|'
dc_rules DCR6h-rules-bold-name 1 'fail theme named in bold in item 1 with theme: published' 's|the published theme (the theme the TL deploys `develop` to)|theme **develop**, the published theme|'
dc_rules DCR6i-rules-no-theme-id-words-ok 0 'result=ok' 's|the published theme (the theme the TL deploys `develop` to)|the published theme (no theme id: the plain host opens it)|'
dc_rules DCR6j-rules-theme-id-digits 1 'fail theme id in item 1 with theme: published' 's|the published theme (the theme the TL deploys `develop` to)|the published theme (theme id: 1563796)|'
sed 's|^theme: Published$||' "$R" > "$DCD/pr-rules/notheme.md"
sed 's|the published theme (the theme the TL deploys `develop` to)|the Develop theme (156379611322)|' "$DCD/stt-rules.md" > "$DCD/stt-rules-v.md"
dc DCR6g-rules-no-theme-key-named-ok 0 'result=ok' file stt "$DCD/stt-rules-v.md" --project-rules "$DCD/pr-rules/notheme.md"
dc_rules DCR7-rules-relative-handle 1 "$HND" 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|`/products/ruby-woo-lipstick`|'
dc_rules DCR8-rules-link-in-item4 1 "$HND" 's|by design\.|by design; https://elc-us-cl-uat.myshopify.com/products/x has none.|'
# DCR9*: a malformed file fails with its named reason, before the draft is read
dc_bad_rules() { # dc_bad_rules <label> <want-substr> <frontmatter body>
  printf -- '---\n%s\n---\n' "$3" > "$DCD/pr-rules/bad.md"
  dc "$1" 1 "fail project rules: $2" file stt "$DCD/stt-rules.md" --project-rules "$DCD/pr-rules/bad.md"
  grep -qx 'rules=invalid' "$DCD/out" && ok || bad "$1-invalid" "$(tr '\n' ';' < "$DCD/out")"
}
dc_bad_rules DCR9a-rules-env-unknown 'environment: "QA" is not DEV, UAT or Prod' 'environment: QA'
dc_bad_rules DCR9b-rules-env-empty 'environment: empty' $'environment:\nlinks: off'
dc_bad_rules DCR9c-rules-unknown-key 'unknown key enviroment' 'enviroment: UAT'
dc_bad_rules DCR9d-rules-links-no-stores 'stores: missing (links: required needs the allowed hosts)' $'environment: UAT\nlinks: required'
dc_bad_rules DCR9e-rules-links-value 'links: "yes" is not required, optional, off' 'links: yes'
dc_bad_rules DCR9f-rules-bad-host 'stores entry 1: host "TODO ask the TL" is not a storefront host' $'links: optional\nstores:\n  - brand: JM\n    host: TODO ask the TL'
dc_bad_rules DCR9g-rules-host-missing 'stores entry 1: host missing' $'links: optional\nstores:\n  - brand: JM'
dc_bad_rules DCR9h-rules-theme-value 'theme: "develop" is not published' 'theme: develop'
dc_bad_rules DCR9i-rules-paths-unknown 'unknown key paths (keys: environment, theme, links, stores)' $'paths:\n  - "x"\nenvironment: UAT'
dc_bad_rules DCR9i2-rules-no-rule-key 'no rule key' ''
dc_bad_rules DCR9j-rules-stray-line 'frontmatter line 3 is not' $'environment: UAT\njust words'
printf 'environment: UAT\n' > "$DCD/pr-rules/nofm.md"
dc DCR9k-rules-no-frontmatter 1 'fail project rules: no --- frontmatter at the top of the file' file stt "$DCD/stt-rules.md" --project-rules "$DCD/pr-rules/nofm.md"
dc DCR9l-rules-file-missing 1 'fail project rules: file missing' file stt "$DCD/stt-rules.md" --project-rules "$DCD/pr-rules/none.md"
# DCR10: rules <file> prints the normalised values; DCR11: usage
dc DCR10-rules-cmd 0 'hosts=elc-us-mc-uat.myshopify.com,elc-us-cl-uat.myshopify.com' rules "$R"
grep -qx 'environment=UAT' "$DCD/out" && grep -qx 'theme=published' "$DCD/out" && grep -qx 'links=required' "$DCD/out" && ok || bad DCR10-values "$(tr '\n' ';' < "$DCD/out")"
printf -- '---\nenvironment: [uat, "Production"]\n---\n' > "$DCD/pr-rules/list.md"
dc DCR10b-rules-inline-list 0 'environment=UAT,Prod' rules "$DCD/pr-rules/list.md"
dc DCR10c-rules-cmd-bad 1 'fail project rules: file missing' rules "$DCD/pr-rules/none.md"
dc DCR11-usage-no-page-link-alone 2 'usage:' file stt "$DCD/stt.md" --no-page-link
dc DCR11b-usage-rules-no-value 2 'usage:' file stt "$DCD/stt.md" --project-rules
dc DCR11c-usage-rules-on-pr 2 'usage:' file pr "$DCD/stt.md" --project-rules "$R"
# DCR12: links: off keeps the general link rule; the environment rule still holds
printf -- '---\nenvironment: UAT\nlinks: off\nstores:\n  - host: elc-us-mc-uat.myshopify.com\n---\n' > "$DCD/pr-rules/off.md"
dc DCR12-rules-links-off-handle 1 "$HND" file stt "$DCD/stt-rules.md" --project-rules "$DCD/pr-rules/off.md"
grep -qF 'no page link' "$DCD/out" && bad DCR12-no-required "$(tr '\n' ';' < "$DCD/out")" || ok
# DCR13*: a page link is a catalog path or the home page on a listed host, bare; item 1 names a listed host; links stay on item 1's stores
NOLINK='fail no page link on a project store in items 2–3'
dc_rules DCR13b-rules-admin-url-no-page 1 "$NOLINK" 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|https://elc-us-mc-uat.myshopify.com/admin/products/8123456|'
grep -qF "$HND" "$DCD/out" && ok || bad DCR13b-admin-url-is-a-handle "$(tr '\n' ';' < "$DCD/out")"
dc_rules DCR13c-rules-password-no-page 1 "$NOLINK" 's|/products/ruby-woo-lipstick|/password|'
dc_rules DCR13d-rules-code-span-link 1 'fail page link not bare' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|`&`|'
dc_rules DCR13e-rules-label-link 1 'fail page link not bare' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|[Ruby Woo](&)|'
dc_rules DCR13f-rules-item1-unlisted-host 1 'fail item 1 names no store host the project rules list' 's|(elc-us-mc-uat\.myshopify\.com)|(mac-uat.example.com)|'
dc_rules DCR13g-rules-cross-store-link 1 'fail page link on a store item 1 does not name (elc-us-cl-uat.myshopify.com)' 's|elc-us-mc-uat\.myshopify\.com/products|elc-us-cl-uat.myshopify.com/products|'
dc_rules DCR13h-rules-two-stores-ok 0 'result=ok' 's|(elc-us-mc-uat\.myshopify\.com)|(elc-us-mc-uat.myshopify.com, elc-us-cl-uat.myshopify.com)|; s|elc-us-mc-uat\.myshopify\.com/products|elc-us-cl-uat.myshopify.com/products|'
# DCR17*: the home page (bare host, `/`, an optional ?query) is a page link in items 2–3; item 1's host mention never is
HOME_URL='s|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|https://elc-us-mc-uat.myshopify.com/|'
dc_rules DCR17a-rules-home-slash-link-ok 0 'page_links=1' "$HOME_URL"
grep -qx 'result=ok' "$DCD/out" && ok || bad DCR17a-home-ok "$(tr '\n' ';' < "$DCD/out")"
dc_rules DCR17b-rules-home-bare-host-ok 0 'page_links=1' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|https://elc-us-mc-uat.myshopify.com|'
dc_rules DCR17c-rules-home-end-of-sentence-ok 0 'page_links=1' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick;|https://elc-us-mc-uat.myshopify.com.|'
dc_rules DCR17d-rules-home-query-ok 0 'page_links=1' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|https://elc-us-mc-uat.myshopify.com/?country=CA|'
dc_rules DCR17e-rules-home-preview-published 1 'fail preview link with theme: published' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|https://elc-us-mc-uat.myshopify.com/?preview_theme_id=156379611322|'
dc_rules DCR17f-rules-item1-url-only 1 "$NOLINK" 's|(elc-us-mc-uat\.myshopify\.com)|(https://elc-us-mc-uat.myshopify.com/)|; s| — https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick||'
grep -qx 'page_links=0' "$DCD/out" && ok || bad DCR17f-item1-counted "$(tr '\n' ';' < "$DCD/out")"
dc_rules DCR17g-rules-item1-url-code-span-ok 0 'page_links=1' 's|(elc-us-mc-uat\.myshopify\.com)|(`https://elc-us-mc-uat.myshopify.com/`)|'
dc_rules DCR17h-rules-home-code-span 1 'fail page link not bare' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|`https://elc-us-mc-uat.myshopify.com/`|'
dc_rules DCR17i-rules-home-label 1 'fail page link not bare' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|[home page](https://elc-us-mc-uat.myshopify.com/)|'
dc_rules DCR17j-rules-home-cross-store 1 'fail page link on a store item 1 does not name (elc-us-cl-uat.myshopify.com)' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick|https://elc-us-cl-uat.myshopify.com/|'
dc_rules DCR17j2-rules-home-cross-store-full-stop 1 'fail page link on a store item 1 does not name (elc-us-cl-uat.myshopify.com)' 's|https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick;|https://elc-us-cl-uat.myshopify.com.|'
dc_rules DCR17k-rules-home-in-item4-no-link 1 "$NOLINK" 's| — https://elc-us-mc-uat\.myshopify\.com/products/ruby-woo-lipstick||; s|by design\.|by design; https://elc-us-mc-uat.myshopify.com/ shows it too.|'
dc_rules DCR17l-rules-home-and-catalog 0 'page_links=2' 's|no active free-delivery offer\.|no active free-delivery offer — https://elc-us-mc-uat.myshopify.com/.|'
dc_rules DCR17m-rules-home-foreign-host 1 "$FOREIGN" 's|no active free-delivery offer\.|no active free-delivery offer — https://elc-us-mc-dev.myshopify.com/.|'
dc_rules DCR17n-rules-unlisted-custom-home-unchanged 0 'foreign_hosts=0' 's|no active free-delivery offer\.|no active free-delivery offer — https://www.maccosmetics.com/.|'
# DCR14: list items at column 0 under their key are YAML too
printf -- '---\nenvironment: UAT\nlinks: required\nstores:\n- brand: MAC US\n  host: elc-us-mc-uat.myshopify.com\n- host: elc-us-cl-uat.myshopify.com\n---\n' > "$DCD/pr-rules/col0.md"
dc DCR14-rules-column0-list 0 'hosts=elc-us-mc-uat.myshopify.com,elc-us-cl-uat.myshopify.com' rules "$DCD/pr-rules/col0.md"
dc DCR14b-rules-column0-list-stt 0 'result=ok' file stt "$DCD/stt-rules.md" --project-rules "$DCD/pr-rules/col0.md"
printf -- '---\nenvironment: UAT\n- stray\n---\n' > "$DCD/pr-rules/col0bad.md"
dc DCR14c-rules-column0-under-scalar 1 'fail project rules: frontmatter line 3 is not' rules "$DCD/pr-rules/col0bad.md"
# DCR15: rules <file> --prose prints the values, then the prose part verbatim; never without --prose
dc DCR15-rules-prose 0 'hosts=elc-us-mc-uat.myshopify.com,elc-us-cl-uat.myshopify.com' rules "$R" --prose
[ "$(sed -n '/^prose:$/,$p' "$DCD/out")" = "$(printf 'prose:\n# Prose the drafter reads; never parsed.')" ] && ok || bad DCR15-prose-body "$(tr '\n' ';' < "$DCD/out")"
dc DCR15b-rules-no-prose 0 'result=ok' rules "$R"
grep -q '^prose' "$DCD/out" && bad DCR15b-prose-leaked "$(tr '\n' ';' < "$DCD/out")" || ok
dc DCR15c-rules-prose-none 0 'prose: none' rules "$DCD/pr-rules/list.md" --prose
dc DCR15d-rules-prose-bad-file 1 'fail project rules: file missing' rules "$DCD/pr-rules/none.md" --prose
grep -q '^prose' "$DCD/out" && bad DCR15d-prose-on-fail "$(tr '\n' ';' < "$DCD/out")" || ok
dc DCR15e-usage-rules-extra 2 'usage:' rules "$R" --prose extra
dc DCR15f-usage-rules-flag-only 2 'usage:' rules --prose
# DCR16*: rules-path — this tree, else the main checkout of a linked worktree, else none; never in git.
# Real repos; HOME and the global/system git config sandboxed so a developer's excludesFile cannot ignore the file.
RPD="$TMP/rp"; mkdir -p "$RPD/home"
rp_git() { HOME="$RPD/home" GIT_CONFIG_NOSYSTEM=1 git -c user.name=t -c user.email=t@example.com "$@"; }
rp() { # rp <label> <dir> <want-first-line> [more expected lines…]: rules-path --cwd <dir>, exact output
  local label="$1" dir="$2"; shift 2
  local rc=0; HOME="$RPD/home" GIT_CONFIG_NOSYSTEM=1 node "$DC" rules-path --cwd "$dir" > "$DCD/out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { bad "$label" "exit $rc :: $(tr '\n' ';' < "$DCD/out")"; return; }
  [ "$(cat "$DCD/out")" = "$(printf '%s\n' "$@")" ] && ok || bad "$label" "got $(tr '\n' ';' < "$DCD/out") want $(printf '%s;' "$@")"
}
RREL=.claude/domaine/steps-to-test.md
rp_repo() { rp_git init -q "$1" && rp_git -C "$1" commit -q --allow-empty -m init; }
rp_file() { mkdir -p "$1/.claude/domaine" && printf -- '---\nenvironment: UAT\n---\n' > "$1/$RREL"; }
rp_repo "$RPD/a"; rp_file "$RPD/a"; RA="$(cd "$RPD/a" && pwd -P)"
rp DCR16a-tree-untracked-excluded "$RPD/a" "rules=tree path=$RA/$RREL" "excluded=$RREL exclude=$RA/.git/info/exclude"
[ "$(grep -cxF "$RREL" "$RA/.git/info/exclude")" = 1 ] && ok || bad DCR16a-exclude-line "$(cat "$RA/.git/info/exclude")"
cp "$RA/.git/info/exclude" "$RPD/a-exclude"
rp DCR16b-second-run-ignored "$RPD/a/.claude" "rules=tree path=$RA/$RREL"
cmp -s "$RA/.git/info/exclude" "$RPD/a-exclude" && ok || bad DCR16b-exclude-grew "$(cat "$RA/.git/info/exclude")"
[ -z "$(rp_git -C "$RA" status --porcelain --untracked-files=all)" ] && ok || bad DCR16b-status-clean "$(rp_git -C "$RA" status --porcelain)"
rp_git -C "$RA" worktree add -q "$RPD/a-wt" 2>/dev/null; RAW="$(cd "$RPD/a-wt" && pwd -P)"
rp DCR16c-worktree-uses-main "$RPD/a-wt" "rules=main path=$RA/$RREL"
rp_file "$RPD/a-wt"; printf -- '---\nenvironment: Prod\n---\n' > "$RAW/$RREL"
rp DCR16d-worktree-own-file-wins "$RPD/a-wt" "rules=tree path=$RAW/$RREL"
cmp -s "$RA/.git/info/exclude" "$RPD/a-exclude" && ok || bad DCR16d-shared-exclude-untouched "$(cat "$RA/.git/info/exclude")"
rp_repo "$RPD/n"; rp DCR16e-no-file "$RPD/n" 'rules=none'
[ -e "$RPD/n/.git/info/exclude" ] && grep -qF "$RREL" "$RPD/n/.git/info/exclude" && bad DCR16e-exclude-written "$(cat "$RPD/n/.git/info/exclude")" || ok
mkdir -p "$RPD/plain"; rp_file "$RPD/plain"; rp DCR16f-non-git "$RPD/plain" 'rules=none'
rp DCR16f2-missing-dir "$RPD/no-such-dir" 'rules=none'
rp_repo "$RPD/t"; rp_file "$RPD/t"; RT="$(cd "$RPD/t" && pwd -P)"; rp_git -C "$RT" add -f "$RREL"; rp_git -C "$RT" commit -q -m rules
rp DCR16g-tracked-warns "$RPD/t" "rules=tree path=$RT/$RREL" "warn=rules_tracked path=$RT/$RREL"
grep -qF "$RREL" "$RT/.git/info/exclude" 2>/dev/null && bad DCR16g-tracked-excluded "$(cat "$RT/.git/info/exclude")" || ok
rp_repo "$RPD/i"; rp_file "$RPD/i"; RI="$(cd "$RPD/i" && pwd -P)"; printf '.claude/*\n' > "$RI/.gitignore"
cp "$RI/.git/info/exclude" "$RPD/i-exclude"
rp DCR16h-already-ignored "$RPD/i" "rules=tree path=$RI/$RREL"
cmp -s "$RI/.git/info/exclude" "$RPD/i-exclude" && ok || bad DCR16h-exclude-touched "$(cat "$RI/.git/info/exclude")"
[ "$(cat "$RI/.gitignore")" = '.claude/*' ] && ok || bad DCR16h-gitignore-touched "$(cat "$RI/.gitignore")"
rp_repo "$RPD/o"; mkdir -p "$RPD/o/.claude/rules"; printf -- '---\nenvironment: UAT\n---\n' > "$RPD/o/.claude/rules/steps-to-test.md"
rp DCR16i-old-location-ignored "$RPD/o" 'rules=none'
# DCR16j: no info dir yet, an exclude without a final newline — created / appended on its own line, other lines kept
rp_repo "$RPD/x"; rp_file "$RPD/x"; RX="$(cd "$RPD/x" && pwd -P)"; rm -rf "$RX/.git/info"
rp DCR16j-info-dir-created "$RPD/x" "rules=tree path=$RX/$RREL" "excluded=$RREL exclude=$RX/.git/info/exclude"
[ "$(cat "$RX/.git/info/exclude")" = "$RREL" ] && ok || bad DCR16j-exclude-body "$(cat "$RX/.git/info/exclude")"
rp_repo "$RPD/y"; rp_file "$RPD/y"; RY="$(cd "$RPD/y" && pwd -P)"; printf '# mine\n*.log' > "$RY/.git/info/exclude"
rp DCR16k-exclude-no-final-newline "$RPD/y" "rules=tree path=$RY/$RREL" "excluded=$RREL exclude=$RY/.git/info/exclude"
[ "$(cat "$RY/.git/info/exclude")" = "$(printf '# mine\n*.log\n%s' "$RREL")" ] && ok || bad DCR16k-exclude-body "$(cat "$RY/.git/info/exclude")"
# DCR16l: a worktree of a bare repo has no main checkout to read: none, never a guess
rp_git init -q --bare "$RPD/bare.git"; rp_git clone -q "$RPD/bare.git" "$RPD/seed" 2>/dev/null; rp_git -C "$RPD/seed" commit -q --allow-empty -m init
rp_git -C "$RPD/seed" push -q origin HEAD:main 2>/dev/null; rp_file "$RPD"; rp_git -C "$RPD/bare.git" worktree add -q "$RPD/bare-wt" main 2>/dev/null
rp DCR16l-bare-common-dir "$RPD/bare-wt" 'rules=none'
# DCR16o–q: untracked and still not ignored after the exclude step — one named warning, never excluded=
rp_repo "$RPD/g"; rp_file "$RPD/g"; RG="$(cd "$RPD/g" && pwd -P)"; printf '!*.md\n' > "$RG/.gitignore"
rp DCR16o-gitignore-reincludes "$RPD/g" "rules=tree path=$RG/$RREL" "warn=rules_not_ignored reason=gitignore_reincludes path=$RG/$RREL"
rp DCR16o2-gitignore-reincludes-rerun "$RPD/g" "rules=tree path=$RG/$RREL" "warn=rules_not_ignored reason=gitignore_reincludes path=$RG/$RREL"
[ "$(grep -cxF "$RREL" "$RG/.git/info/exclude")" = 1 ] && ok || bad DCR16o-exclude-line "$(cat "$RG/.git/info/exclude")"
[ "$(cat "$RG/.gitignore")" = '!*.md' ] && ok || bad DCR16o-gitignore-touched "$(cat "$RG/.gitignore")"
rp_repo "$RPD/w"; rp_file "$RPD/w"; RW="$(cd "$RPD/w" && pwd -P)"; chmod 444 "$RW/.git/info/exclude"
if [ -w "$RW/.git/info/exclude" ]; then ok; else # root writes a 444 file anyway: nothing to prove there
  rp DCR16p-exclude-unwritable "$RPD/w" "rules=tree path=$RW/$RREL" "warn=rules_not_ignored reason=exclude_unwritable path=$RW/$RREL"
fi
chmod 644 "$RW/.git/info/exclude"
rp_repo "$RPD/s"; RS="$(cd "$RPD/s" && pwd -P)"; rp_file "$RPD/shared"; ln -s "$RPD/shared/.claude" "$RS/.claude"
rp DCR16q-check-ignore-failed "$RPD/s" "rules=tree path=$RS/$RREL" "warn=rules_not_ignored reason=check_ignore_failed path=$RS/$RREL"
dc DCR16m-usage-cwd-no-value 2 'usage:' rules-path --cwd
dc DCR16n-usage-extra 2 'usage:' rules-path extra

cat > "$DCD/pr.md" <<MD
## Summary

The scent notes heading wrapped on small phones. It now stays on one line. $SENT

## Jira ticket

[ELC-1](https://example.atlassian.net/browse/ELC-1)

|                |                 |
| -------------- | --------------- |
| **Theme ID**   | \`123\`           |
| **Preview**    | [PDP](https://s.myshopify.com/products/x?preview_theme_id=123) |

## To check

1. Open the PDP preview. The heading stays on one line.

## Screenshots

_Drag in: \`heading.png\` (in \`.claude/tasks/ELC-1/tmp/\`)_

## Changes

- \`sections/scent-notes.liquid\` — the heading no longer wraps.
MD
dc DC9-pr-good 0 'result=ok' file pr "$DCD/pr.md" --theme
grep -q '^summary_sentences=3$' "$DCD/out" && grep -q '^long_sentences=0$' "$DCD/out" && ok || bad DC9-pr-counts "$(tr '\n' ';' < "$DCD/out")"
grep -v '^## Changes' "$DCD/pr.md" > "$DCD/pr-nochanges.md"
dc DC10-pr-missing-core 1 'fail section missing: Changes (a `## Changes` heading line)' file pr "$DCD/pr-nochanges.md"
# DC10b: the drafter's failing shape — a bare Summary paragraph and a `Jira:` line — names both headings
awk 'NR <= 2 { next } /^## Jira ticket$/ { j = 1; next } j && /^\[ELC-1\]/ { print "Jira: " $0; j = 0; next } j && /^$/ { next } 1' "$DCD/pr.md" > "$DCD/pr-bare.md"
dc DC10b-pr-bare-summary 1 'fail section missing: Summary (a `## Summary` heading line)' file pr "$DCD/pr-bare.md"
grep -qF 'fail section missing: Jira ticket (a `## Jira ticket` heading line)' "$DCD/out" && ok || bad DC10b-jira "$(tr '\n' ';' < "$DCD/out")"
sed 's/^## Jira ticket$/**Jira ticket:**/' "$DCD/pr.md" > "$DCD/pr-boldjira.md"
dc DC10c-pr-bold-label-lenient 0 'result=ok' file pr "$DCD/pr-boldjira.md"
# DC10d: body-sections.md shows every heading the check names in its fail line
for h in Summary 'Jira ticket' 'To check' Screenshots Changes; do
  grep -qF "## $h" "$ROOT/plugins/fe/skills/create-pull-request/reference/body-sections.md" && ok || bad "DC10d-doc-heading-$h" "body-sections.md lacks '## $h'"
done
grep -v '^| \*\*' "$DCD/pr.md" > "$DCD/pr-notable.md"
dc DC9b-pr-good-default 0 'result=ok' file pr "$DCD/pr.md"
dc DC11-pr-theme-table 1 "fail theme preview table missing (pass --no-preview only with the developer's explicit no-preview answer)" file pr "$DCD/pr-notable.md"
dc DC11a-pr-theme-flag-noop 1 'fail theme preview table missing' file pr "$DCD/pr-notable.md" --theme
mkdir -p "$DCD/np-none" "$DCD/np-other" "$DCD/np-rec"
for d in np-none np-other np-rec; do cp "$DCD/pr-notable.md" "$DCD/$d/pr-body.md"; done
printf -- '- 2026-10-21 preview-decision: create\n' > "$DCD/np-other/notes.md"
printf -- '# notes\n- 2026-10-21 Preview-Decision: No Preview — skip it, docs only\n' > "$DCD/np-rec/notes.md"
dc DC11b-pr-no-preview-no-notes 1 "fail theme preview table missing (--no-preview needs a 'preview-decision: no preview' line in $DCD/np-none/notes.md)" file pr "$DCD/np-none/pr-body.md" --no-preview
grep -q '^no_preview=unrecorded$' "$DCD/out" && ok || bad DC11b-state "$(tr '\n' ';' < "$DCD/out")"
dc DC11d-pr-no-preview-unrecorded 1 "fail theme preview table missing (--no-preview needs a 'preview-decision: no preview' line in $DCD/np-other/notes.md)" file pr "$DCD/np-other/pr-body.md" --no-preview
dc DC11e-pr-no-preview-recorded 0 'no_preview=recorded' file pr "$DCD/np-rec/pr-body.md" --no-preview
grep -q 'theme preview table' "$DCD/out" && bad DC11e-no-table-fail "$(tr '\n' ';' < "$DCD/out")" || ok
dc DC11f-pr-no-flag-state 1 'no_preview=off' file pr "$DCD/np-rec/pr-body.md"
dc DC11c-stt-no-preview 2 'usage:' file stt "$DCD/stt.md" --no-preview
awk '/^## To check/ { print "## Screenshots"; print ""; print "x"; print ""; print; next } /^## Screenshots/ { skip = 1; next } skip && /^## / { skip = 0 } !skip' "$DCD/pr.md" > "$DCD/pr-order.md"
dc DC12-pr-order 1 'fail core sections out of order' file pr "$DCD/pr-order.md"
printf '\n## Dependencies\n\nNone\n' | cat "$DCD/pr.md" - > "$DCD/pr-none.md"
dc DC13-pr-none 1 'fail None/N/A placeholder' file pr "$DCD/pr-none.md"
sed 's/^The scent notes heading wrapped on small phones\./The scent notes heading on the product page wrapped onto two lines on small phones because the old snippet set a fixed width./' "$DCD/pr.md" > "$DCD/pr-long.md"
dc DC14-pr-long-sentence 1 'long_sentences=1' file pr "$DCD/pr-long.md"
dc DC15-pr-empty 1 'fail file empty' file pr "$DCD/empty.md"
awk 'NR == 1 { next } NR == 2 { next } NR == 3 { print "**Summary:** The scent notes heading on the product page wrapped onto two lines on small phones before this small change."; next } 1' "$DCD/pr.md" > "$DCD/pr-bold.md"
dc DC15b-pr-bold-summary-19 0 'long_sentences=0' file pr "$DCD/pr-bold.md"
dc_attr() { # dc_attr <label> <want-rc> <line>
  printf '%s\n' "$3" | cat "$DCD/pr.md" - > "$DCD/pr-attr.md"; dc "$1" "$2" - file pr "$DCD/pr-attr.md"
}
dc_attr DC16-attr-claude 1 'Co-Authored-By: Claude <noreply@anthropic.com>'
dc_attr DC16-attr-fable 1 'Co-Authored-By: Fable 5 <noreply@anthropic.com>'
dc_attr DC16-attr-bare 1 'noreply@anthropic.com'
dc_attr DC16-attr-footer 1 '🤖 Generated with [Claude Code](https://claude.com/claude-code)'
dc_attr DC16-attr-human 0 'Co-Authored-By: Ann <ann@example.com>'
dc_attr DC16-attr-lookalike 0 'Co-Authored-By: Jane <jane@anthropic.example.com>'
dc_attr DC16-attr-not-anthropic 0 'Co-Authored-By: Jane <jane@notanthropic.community>'
printf 'Co-Authored-By: Claude <noreply@anthropic.com>\n' | cat "$DCD/stt.md" - > "$DCD/stt-attr.md"
dc DC16-attr-stt 1 'fail AI attribution' file stt "$DCD/stt-attr.md"

dc DC17-receipt-escalate 0 'kind=escalate' receipt stt <<TXT
ESCALATE
- question: Which theme does QA test on?
  context: the ticket names none; $SENT
  options: [the UAT theme, "ask the TL, then decide"]
TXT
dc DC18-receipt-empty-question 1 'fail item 1 question empty' receipt stt <<'TXT'
ESCALATE
- question:
  context: x
  options: [a, b]
TXT
dc DC19-receipt-one-option 1 'fail item 1 options fewer than 2' receipt stt <<'TXT'
ESCALATE
- question: q?
  context: x
  options: [a]
TXT
# DC20/DC21: LOOKUP is gone — the stt drafter writes data as properties and never asks for a store lookup
dc DC20-receipt-lookup 1 'fail LOOKUP is not a receipt kind any more' receipt stt <<'TXT'
LOOKUP
- store: s.myshopify.com
  handle: -
  need: a product with three scent notes
TXT
grep -q '^kind=lookup$' "$DCD/out" && ok || bad DC20-kind "$(tr '\n' ';' < "$DCD/out")"
dc DC21-receipt-lookup-pr 1 'fail LOOKUP is not a receipt kind any more' receipt pr <<'TXT'
LOOKUP
- store: s.myshopify.com
  need: x
TXT
dc DC22-receipt-written-stt 0 'kind=written' receipt stt <<TXT
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
report: 4 items, 2 setup bullets, 4 edge cases, 108 words $SENT
TXT
# DC22b–DC22e: a ticket with no AC — the stt receipt carries ac: empty with a one-line ac_proposal, never one without the other
dc DC22b-receipt-ac-proposal 0 'result=ok' receipt stt <<TXT
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
ac: empty
ac_proposal: each card image downloads once in DevTools > Network on the preview theme $SENT
report: 4 items, 2 setup bullets, 2 edge cases, 90 words
TXT
dc DC22c-receipt-ac-empty-no-proposal 1 'fail ac_proposal empty with ac: empty' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
ac: empty
report: r
TXT
dc DC22d-receipt-proposal-without-ac-empty 1 'fail ac_proposal without ac: empty' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
ac_proposal: each card image downloads once
report: r
TXT
dc DC22e-receipt-ac-proposal-blank 1 'fail ac_proposal empty with ac: empty' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
ac: empty
ac_proposal:
report: r
TXT
# DC22f–DC22i: project rules — the page-link waiver reads 'none — <why>'; pages_needed is a non-empty list; never both
dc DC22f-receipt-page-links-waiver 0 'result=ok' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
page_links: none — an admin-only change: no storefront page shows it
report: r
TXT
dc DC22g-receipt-page-links-bad 1 "fail page_links is not 'none — <why>'" receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
page_links: skipped
report: r
TXT
dc DC22h-receipt-pages-needed 0 'result=ok' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
pages_needed:
  - elc-us-mc-uat.myshopify.com: a product with 3+ shades where 1 is sold out
report: r
TXT
dc DC22i-receipt-pages-needed-and-waiver 1 'fail pages_needed with page_links: none' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
page_links: none — no page
pages_needed:
  - elc-us-mc-uat.myshopify.com: a product
report: r
TXT
dc DC22j-receipt-pages-needed-empty 1 'fail pages_needed empty' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
unconfirmed: []
pages_needed:
report: r
TXT
dc DC23-receipt-pr-no-title 1 'fail title empty' receipt pr <<'TXT'
written: /repo/.claude/tasks/ELC-1/pr-body.md
pr_summary: |
  The heading wrapped. It now stays on one line.
screenshots: [/repo/.claude/tasks/ELC-1/tmp/heading.png]
unconfirmed: []
report: no conditional sections, 1 file in Changes
TXT
dc DC24-receipt-pr-good 0 'result=ok' receipt pr <<'TXT'
written: /repo/.claude/tasks/ELC-1/pr-body.md
title: [ELC-1][Bug] Scent notes heading stays on one line
pr_summary: |
  The heading wrapped. It now stays on one line.
screenshots: []
capture: the PDP on a 375 px phone, scent notes in view
unconfirmed: []
report: no conditional sections, 1 file in Changes
TXT
dc DC25-receipt-pr-no-capture 1 'fail capture empty with screenshots: []' receipt pr <<'TXT'
written: /repo/.claude/tasks/ELC-1/pr-body.md
title: t
pr_summary: s.
screenshots: []
unconfirmed: []
report: r
TXT
dc DC26-receipt-wrong-path 1 'fail written is not an absolute path ending in /steps-to-test.md' receipt stt <<'TXT'
written: /repo/.claude/tasks/ELC-1/pr-body.md
unconfirmed: []
report: r
TXT
dc DC27-receipt-two-kinds 1 'fail several kinds in one reply' receipt stt <<'TXT'
ESCALATE
- question: q?
  context: c
  options: [a, b]
written: /repo/.claude/tasks/ELC-1/steps-to-test.md
TXT
dc DC28-receipt-none 1 'fail no kind' receipt stt <<'TXT'
Here is the draft you asked for.
TXT
dc DC29-receipt-five-questions 1 'fail more than 4 questions' receipt stt <<'TXT'
ESCALATE
- question: 1?
  context: c
  options: [a, b]
- question: 2?
  context: c
  options: [a, b]
- question: 3?
  context: c
  options: [a, b]
- question: 4?
  context: c
  options: [a, b]
- question: 5?
  context: c
  options: [a, b]
TXT
dc DC30-receipt-answer 0 'kind=answer' receipt stt <<'TXT'
answer: step 3 checks the mobile breakpoint the AC names.
TXT
dc DC30b-receipt-answer-next-line 0 'kind=answer' receipt stt <<'TXT'
answer:
Step 3 checks the mobile breakpoint the AC names.
TXT
dc DC30c-receipt-answer-blank 1 'fail answer empty' receipt stt <<'TXT'
answer:
TXT
dc DC30d-receipt-block-options 0 'result=ok' receipt stt <<'TXT'
ESCALATE
- question: Which theme does QA test on?
  context: the ticket names none
  options:
    - the UAT theme
    - ask the TL
TXT
dc DC30e-receipt-block-one-option 1 'fail item 1 options fewer than 2' receipt stt <<'TXT'
ESCALATE
- question: q?
  context: c
  options:
    - a
TXT
dc DC31-help 0 'usage: drafter-check.cjs' --help
dc DC32-usage-bad-kind 2 'usage:' file xx "$DCD/stt.md"
dc DC33-usage-stt-theme 2 'usage:' file stt "$DCD/stt.md" --theme

# file jira — the Jira PR-link comment: the PR line, a brief only with content, nothing that rots
printf 'PR: https://github.com/o/r/pull/12 — [ELC-1] feat: add scent notes %s\n' "$SENT" > "$DCD/jira.md"
dc DC34-jira-pr-line-only 0 'brief_lines=0' file jira "$DCD/jira.md"
cat > "$DCD/jira-brief.md" <<MD
PR: https://github.com/o/r/pull/12 — [ELC-1] feat: add scent notes

- Adds the Scent notes section to the product page. $SENT
- **TA deviations:** the block uses a metaobject, not a metafield list, to keep the order editable.
- **Open questions:** empty-state copy for products with no notes?
MD
dc DC35-jira-brief-ok 0 'brief_lines=3' file jira "$DCD/jira-brief.md"
printf 'PR: https://github.com/o/r/pull/12 — t\nAdds the section. %s\nThe list caps at 10 notes.\n' "$SENT" > "$DCD/jira-plain.md"
dc DC35b-jira-brief-not-bullets 1 'fail brief line is not a bullet' file jira "$DCD/jira-plain.md"
printf 'See https://github.com/o/r/pull/12\n' > "$DCD/jira-noline.md"
dc DC36-jira-no-pr-line 1 "fail line 1 is not 'PR: <url> — <title>'" file jira "$DCD/jira-noline.md"
printf 'PR: https://github.com/o/r/pull/12 — t\nPreview: https://s.myshopify.com/products/x?preview_theme_id=123456789012 %s\n' "$SENT" > "$DCD/jira-preview.md"
dc DC37-jira-preview-link 1 'fail preview theme link' file jira "$DCD/jira-preview.md"
printf 'PR: https://github.com/o/r/pull/12 — t\nEdit it in https://admin.shopify.com/store/x/themes/987654321/editor\n' > "$DCD/jira-editor.md"
dc DC38-jira-editor-url 1 'fail editor URL' file jira "$DCD/jira-editor.md"
printf 'PR: https://github.com/o/r/pull/12 — t\nPushed to theme id 155512345678.\n' > "$DCD/jira-themeid.md"
dc DC39-jira-theme-id 1 'fail theme id' file jira "$DCD/jira-themeid.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n- Adds the section.\n- **Known limits:**\n- **Open questions:** none yet\n' > "$DCD/jira-emptylabel.md"
dc DC40-jira-empty-label 1 'fail label with no content' file jira "$DCD/jira-emptylabel.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n- **Known limits:** N/A\n' > "$DCD/jira-na.md"
dc DC41-jira-none 1 'fail None/N/A placeholder' file jira "$DCD/jira-na.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n- 1\n- 2\n- 3\n- 4\n- 5\n- 6\n- 7\n' > "$DCD/jira-long.md"
dc DC42-jira-brief-too-long 1 'fail brief longer than 6 lines' file jira "$DCD/jira-long.md"
printf 'PR: https://github.com/o/r/pull/12 — t\nmode: jira\n' > "$DCD/jira-briefkey.md"
dc DC43-jira-brief-text 1 'fail brief text in the comment' file jira "$DCD/jira-briefkey.md"
printf 'PR: https://github.com/o/r/pull/12 — t\nCo-Authored-By: Claude <noreply@anthropic.com>\n' > "$DCD/jira-attr.md"
dc DC44-jira-attribution 1 'fail AI attribution' file jira "$DCD/jira-attr.md"
# DC44a–DC44g: a GFM table only with --table (the developer asked for one); its rows are no brief lines
{ cat "$DCD/jira-brief.md"; printf '\n| Icon | Change |\n| --- | --- |\n'; for n in 1 2 3 4 5 6 7 8; do printf '| icon-%s | re-pulled |\n' "$n"; done; } > "$DCD/jira-table.md"
dc DC44a-jira-table-flag-ok 0 'brief_lines=3' file jira "$DCD/jira-table.md" --table
grep -qx 'tables=1' "$DCD/out" && ok || bad DC44a-tables-count "$(tr '\n' ';' < "$DCD/out")"
dc DC44b-jira-table-no-flag 1 "fail table in the comment" file jira "$DCD/jira-table.md"
grep -qF 'fail brief longer than 6 lines' "$DCD/out" && bad DC44b-rows-counted "$(tr '\n' ';' < "$DCD/out")" || ok
printf 'PR: https://github.com/o/r/pull/12 — t\n\n| Icon | Change |\n|---|---|\n| a | b |\n' > "$DCD/jira-table-only.md"
dc DC44c-jira-table-no-brief-ok 0 'brief_lines=0' file jira "$DCD/jira-table-only.md" --table
printf 'PR: https://github.com/o/r/pull/12 — t\n\n- Re-pulls the icons.\n| a | b |\n| c | d |\n' > "$DCD/jira-pipes.md"
dc DC44d-jira-pipes-not-a-table 1 'fail brief line is not a bullet' file jira "$DCD/jira-pipes.md" --table
grep -qx 'tables=0' "$DCD/out" && ok || bad DC44d-tables-zero "$(tr '\n' ';' < "$DCD/out")"
printf 'PR: https://github.com/o/r/pull/12 — t\n\n- Adds a | b toggle.\n' > "$DCD/jira-pipe-bullet.md"
dc DC44e-jira-pipe-in-bullet-ok 0 'tables=0' file jira "$DCD/jira-pipe-bullet.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n\n| Theme | Id |\n| --- | --- |\n| preview | 155512345678 |\n' > "$DCD/jira-table-rot.md"
dc DC44f-jira-table-row-rots 1 'fail theme id' file jira "$DCD/jira-table-rot.md" --table
dc DC44g-usage-stt-table 2 'usage:' file stt "$DCD/stt.md" --table
printf 'PR: https://github.com/o/r/pull/12 — t\n- Adds the section.\ntable: the changed icons\n' > "$DCD/jira-briefkey-table.md"
dc DC44h-jira-brief-table-key 1 'fail brief text in the comment' file jira "$DCD/jira-briefkey-table.md" --table
# DC44i–DC44u: --extended (the developer asked for more than the brief) — the first block after the PR
# line is the brief, the rest is exempt from the count and the bullet check, never from rot/heading/attribution
{ cat "$DCD/jira-brief.md"; printf '\nThe scent notes come from the product metaobject, in the order set in the admin.\n'; for n in 1 2 3 4 5 6 7 8; do printf 'Detail line %s about the change.\n' "$n"; done; } > "$DCD/jira-ext.md"
dc DC44i-jira-extended-ok 0 'brief_lines=3' file jira "$DCD/jira-ext.md" --extended
grep -qx 'extended_lines=9' "$DCD/out" && ok || bad DC44i-extended-count "$(tr '\n' ';' < "$DCD/out")"
dc DC44j-jira-extension-without-flag 1 'fail brief longer than 6 lines' file jira "$DCD/jira-ext.md"
grep -qx 'extended_lines=0' "$DCD/out" && ok || bad DC44j-extended-zero "$(tr '\n' ';' < "$DCD/out")"
{ cat "$DCD/jira-brief.md"; printf '\n## Details\nThe notes keep their admin order.\n'; } > "$DCD/jira-ext-heading.md"
dc DC44k-jira-extension-heading 1 'fail heading in the comment' file jira "$DCD/jira-ext-heading.md" --extended
{ cat "$DCD/jira-brief.md"; printf '\nPreview: https://s.myshopify.com/products/x?preview_theme_id=123456789012\n'; } > "$DCD/jira-ext-rot.md"
dc DC44l-jira-extension-rots 1 'fail preview theme link' file jira "$DCD/jira-ext-rot.md" --extended
{ cat "$DCD/jira-brief.md"; printf '\nCo-Authored-By: Claude <noreply@anthropic.com>\n'; } > "$DCD/jira-ext-attr.md"
dc DC44m-jira-extension-attribution 1 'fail AI attribution' file jira "$DCD/jira-ext-attr.md" --extended
{ cat "$DCD/jira-brief.md"; printf '\nKnown limits: N/A\n'; } > "$DCD/jira-ext-na.md"
dc DC44n-jira-extension-none 1 'fail None/N/A placeholder' file jira "$DCD/jira-ext-na.md" --extended
printf 'PR: https://github.com/o/r/pull/12 — t\n\n- 1\n- 2\n- 3\n- 4\n- 5\n- 6\n- 7\n\nMore detail.\n' > "$DCD/jira-ext-long.md"
dc DC44o-jira-extended-brief-too-long 1 'fail brief longer than 6 lines' file jira "$DCD/jira-ext-long.md" --extended
{ cat "$DCD/jira-brief.md"; printf '\n| Icon | Change |\n| --- | --- |\n| a | b |\n'; } > "$DCD/jira-ext-table.md"
dc DC44p-jira-extension-table-no-flag 1 'fail table in the comment' file jira "$DCD/jira-ext-table.md" --extended
dc DC44q-jira-extension-table-flag-ok 0 'extended_lines=0' file jira "$DCD/jira-ext-table.md" --extended --table
# DC44r: brief: no + extended: — a first block that opens with no bullet is no brief, it opens the extension
printf 'PR: https://github.com/o/r/pull/12 — t\n\nThe scent notes come from the product metaobject.\n\n- a\n- b\n' > "$DCD/jira-ext-plain.md"
dc DC44r-jira-extended-no-brief-ok 0 'brief_lines=0' file jira "$DCD/jira-ext-plain.md" --extended
grep -qx 'extended_lines=3' "$DCD/out" && ok || bad DC44r-extended-count "$(tr '\n' ';' < "$DCD/out")"
dc DC44r2-jira-no-brief-prose-without-flag 1 'fail brief line is not a bullet' file jira "$DCD/jira-ext-plain.md"
# DC44r3: a first block that mixes a bullet with prose is still the brief and fails its bullet check
printf 'PR: https://github.com/o/r/pull/12 — t\n\n- Adds the section.\nPlain prose in the brief.\n\nMore detail.\n' > "$DCD/jira-ext-mixed.md"
dc DC44r3-jira-extended-mixed-brief 1 'fail brief line is not a bullet' file jira "$DCD/jira-ext-mixed.md" --extended
# DC44r4: a first block that opens with a bare label is a labelled list the developer asked for, not the brief
{ printf 'PR: https://github.com/o/r/pull/12 — t\n\nDone:\n'; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do printf -- '- Change %s.\n' "$n"; done
  printf '\nPer design:\n'; for n in 1 2 3 4 5 6 7; do printf -- '- Spec %s.\n' "$n"; done; } > "$DCD/jira-ext-labelled.md"
dc DC44r4-jira-extended-labelled-list-ok 0 'brief_lines=0' file jira "$DCD/jira-ext-labelled.md" --extended
grep -qx 'extended_lines=21' "$DCD/out" && ok || bad DC44r4-extended-count "$(tr '\n' ';' < "$DCD/out")"
dc DC44r5-jira-labelled-list-without-flag 1 'fail brief longer than 6 lines' file jira "$DCD/jira-ext-labelled.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n\n**Done:**\n- Adds the section.\n- Reads the metaobject.\n\n- N/A\n' > "$DCD/jira-ext-bold-label.md"
dc DC44r6-jira-extended-labelled-list-still-checked 1 'fail None/N/A placeholder' file jira "$DCD/jira-ext-bold-label.md" --extended
grep -qx 'brief_lines=0' "$DCD/out" && ok || bad DC44r6-no-brief "$(tr '\n' ';' < "$DCD/out")"
dc DC44s-jira-extended-pr-line-only 0 'extended_lines=0' file jira "$DCD/jira.md" --extended
{ cat "$DCD/jira-brief.md"; printf '\nextended: the developer wants the metaobject explained\n'; } > "$DCD/jira-ext-key.md"
dc DC44s2-jira-extension-brief-key 1 'fail brief text in the comment' file jira "$DCD/jira-ext-key.md" --extended
dc DC44t-usage-stt-extended 2 'usage:' file stt "$DCD/stt.md" --extended
dc DC44u-usage-pr-extended 2 'usage:' file pr "$DCD/stt.md" --extended
dc DC45-receipt-jira-good 0 'kind=written' receipt jira <<'TXT'
written: /w/.claude/tasks/ELC-1/jira-comment.md
unconfirmed: []
report: PR line + 3-line brief
TXT
dc DC46-receipt-jira-wrong-path 1 'fail written is not an absolute path ending in /jira-comment.md' receipt jira <<'TXT'
written: /w/.claude/tasks/ELC-1/pr-body.md
unconfirmed: []
report: r
TXT
dc DC47-usage-jira-theme 2 'usage:' file jira "$DCD/jira.md" --theme
printf 'PR: https://github.com/o/r/pull/12 — t\n- Adds the section.\n- Known limits: none\n' > "$DCD/jira-na-plain.md"
dc DC48-jira-none-plain-label 1 'fail None/N/A placeholder' file jira "$DCD/jira-na-plain.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n- Open questions: N/A\n' > "$DCD/jira-na-bullet.md"
dc DC48b-jira-none-bullet-label 1 'fail None/N/A placeholder' file jira "$DCD/jira-na-bullet.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n- **Known limits:** the list caps at 10 notes.\n- Open questions for QA/PM: empty-state copy?\n' > "$DCD/jira-label-para.md"
dc DC49-jira-label-inline-ok 0 'brief_lines=2' file jira "$DCD/jira-label-para.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n- Adds the section.\n- **Known limits:**\n' > "$DCD/jira-label-last.md"
printf 'PR: https://github.com/o/r/pull/12 — t\n- **Known limits:**\n- Desktop: the list caps at 10 notes.\n' > "$DCD/jira-label-bullet-colon.md"
dc DC49c-jira-label-bullet-colon-ok 0 'brief_lines=2' file jira "$DCD/jira-label-bullet-colon.md"
dc DC49b-jira-label-last 1 'fail label with no content' file jira "$DCD/jira-label-last.md"
# DC49d–h: a bullet that is one bold sentence is content anywhere; a bare bold label still fails
printf 'PR: https://github.com/a/b/pull/12 — fix: thing\n- Plain line about the change.\n- **After deploy, the panel is visible on the comparison page.**\n' > "$DCD/jira-bold-sentence-last.md"
dc DC49d-jira-bold-sentence-last-ok 0 'brief_lines=2' file jira "$DCD/jira-bold-sentence-last.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- **After deploy, the panel is visible on the comparison page.**\n- **Desktop:** the panel sits under the gallery.\n' > "$DCD/jira-bold-sentence-before-label.md"
dc DC49e-jira-bold-sentence-before-label-ok 0 'brief_lines=2' file jira "$DCD/jira-bold-sentence-before-label.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **Desktop**\n' > "$DCD/jira-bold-label-last.md"
dc DC49f-jira-bold-label-last 1 'fail label with no content' file jira "$DCD/jira-bold-label-last.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- **Desktop:**\n- the panel sits under the gallery.\n' > "$DCD/jira-bold-colon-content.md"
dc DC49g-jira-bold-colon-then-content-ok 0 'brief_lines=2' file jira "$DCD/jira-bold-colon-content.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- **Note**:\n- **Desktop:** the panel sits under the gallery.\n' > "$DCD/jira-label-then-label.md"
dc DC49h-jira-label-then-label 1 'fail label with no content' file jira "$DCD/jira-label-then-label.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- Desktop:\n' > "$DCD/jira-plain-label-last.md"
dc DC49i-jira-plain-label-last 1 'fail label with no content' file jira "$DCD/jira-plain-label-last.md"
# DC49j–n: an ellipsis, a stop inside a bracket or quote and a CJK stop end a sentence; one word with a stop is a label
for c in 'j|ellipsis|The panel is visible…' 'k|bracket|The panel is visible (see the comparison page.)' 'l|quote|The panel is "visible."' 'm|cjk|パネルが表示されます。'; do
  IFS='|' read -r id nm txt <<<"$c"
  printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **%s**\n' "$txt" > "$DCD/jira-sentence-$nm.md"
  dc "DC49$id-jira-bold-sentence-$nm-ok" 0 'brief_lines=2' file jira "$DCD/jira-sentence-$nm.md"
done
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **Desktop.**\n' > "$DCD/jira-label-stop.md"
dc DC49n-jira-one-word-stop-is-label 1 'fail label with no content' file jira "$DCD/jira-label-stop.md"
# DC49o–s: a bold span with end punctuation is a sentence only at four or more words
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **What to check?**\n' > "$DCD/jira-label-question.md"
dc DC49o-jira-bold-question-label-last 1 'fail label with no content' file jira "$DCD/jira-label-question.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- **What changed?**\n- **Desktop:** the panel sits under the gallery.\n' > "$DCD/jira-label-question-then-label.md"
dc DC49p-jira-bold-question-then-label 1 'fail label with no content' file jira "$DCD/jira-label-question-then-label.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **Known limits.**\n' > "$DCD/jira-label-two-words-stop.md"
dc DC49q-jira-bold-two-words-stop-is-label 1 'fail label with no content' file jira "$DCD/jira-label-two-words-stop.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **Nothing else was changed.**\n' > "$DCD/jira-sentence-four-words.md"
dc DC49r-jira-bold-four-words-ok 0 'brief_lines=2' file jira "$DCD/jira-sentence-four-words.md"
# DC49s–u: a bold span of four or more words is content without a stop; a 1–3 word span stays a label
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **After deploy, the banner is visible on the PDP**\n' > "$DCD/jira-sentence-no-stop.md"
dc DC49s-jira-bold-sentence-no-stop-ok 0 'brief_lines=2' file jira "$DCD/jira-sentence-no-stop.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **Note:**\n' > "$DCD/jira-label-note-last.md"
dc DC49t-jira-bold-note-label-last 1 'fail label with no content' file jira "$DCD/jira-label-note-last.md"
printf 'PR: https://github.com/a/b/pull/12 — t\n- Adds the section.\n- **See screenshots below**\n' > "$DCD/jira-label-three-words.md"
dc DC49u-jira-bold-three-words-is-label 1 'fail label with no content' file jira "$DCD/jira-label-three-words.md"

echo "fe-scripts-sim: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then printf '%s' "$failures"; exit 1; fi
