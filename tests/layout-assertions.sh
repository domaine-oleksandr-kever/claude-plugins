#!/usr/bin/env bash
# Layout + version-sync assertions for the multi-harness packaging (M2).
# Every per-host manifest under plugins/fnd/.*-plugin/ must parse, carry the canonical
# plugin name, and stamp the SAME version as the Claude Code manifest (the version stamp
# is the cache-invalidation mechanism on the version-cache hosts — drift there reads as
# "nothing to update"). Every root marketplace file must resolve to a plugin dir that
# exists and holds a manifest. Manifest paths stay relative with no `..` (host loaders
# refuse to escape the plugin root).
# Discovery is by glob, so a host manifest added later is covered without editing this file.
# Exit 0 = layout green.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN_DIR="$ROOT/plugins/fnd"
CANON="$PLUGIN_DIR/.claude-plugin/plugin.json"
CURSOR_MANIFEST="$PLUGIN_DIR/.cursor-plugin/plugin.json"
CODEX_MANIFEST="$PLUGIN_DIR/.codex-plugin/plugin.json"
NODE_BIN="$(command -v node)"

pass=0; fail=0; failures=""
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); failures="${failures}  [$1] $2
"; }

# jval <file> <dotted.path> — scalar at that path, empty string when absent or unparseable
jval() {
  "$NODE_BIN" -e '
    const fs = require("fs");
    let m;
    try { m = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { process.exit(1); }
    let v = m;
    for (const k of process.argv[2].split(".")) {
      if (v === null || typeof v !== "object") { v = undefined; break; }
      v = v[k];
    }
    process.stdout.write(v === undefined || v === null ? "" : String(v));
  ' "$1" "$2" 2>/dev/null
}

# jsources <file> — one `name<TAB>source` row per marketplace plugin entry
jsources() {
  "$NODE_BIN" -e '
    const fs = require("fs");
    let m;
    try { m = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { process.exit(1); }
    for (const p of m.plugins || []) process.stdout.write(`${p.name}\t${p.source}\n`);
  ' "$1" 2>/dev/null
}

parses() { "$NODE_BIN" -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$1" 2>/dev/null; }

# missing_modules <hooks.json> — one line per `modules` path that does not exist; exit 1 = unparseable
missing_modules() {
  "$NODE_BIN" -e '
    const fs = require("fs"), path = require("path");
    let m;
    try { m = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { process.exit(1); }
    for (const rel of Array.isArray(m.modules) ? m.modules : [])
      if (!fs.existsSync(path.join(path.dirname(process.argv[1]), rel))) console.log(rel);
  ' "$1" 2>/dev/null
}

# ------------------------------------------------------------------ required files --
# Every packaging and install-path file is listed here BY NAME: the per-host blocks below are
# guarded on existence, so without this list a deleted manifest would take its own assertions
# with it — and a bundled script deleted with its suite would leave nothing red anywhere.
# NB the asymmetry: json-slim.cjs and log-slim.cjs are NOT listed here either — widening this list
# to every bundled script is a separate change. scratch-hygiene.cjs is listed because it is NEW and
# its only coverage lives inside ANOTHER module's suite (tests/json-slim-fixtures.mjs).
for f in "$CANON" \
         "$ROOT/.claude-plugin/marketplace.json" \
         "$CURSOR_MANIFEST" \
         "$ROOT/.cursor-plugin/marketplace.json" \
         "$CODEX_MANIFEST" \
         "$ROOT/scripts/install.sh" \
         "$ROOT/scripts/bootstrap.sh" \
         "$PLUGIN_DIR/scripts/doctor.cjs" \
         "$PLUGIN_DIR/scripts/bump-version.cjs" \
         "$PLUGIN_DIR/scripts/opencode-config.cjs" \
         "$PLUGIN_DIR/scripts/scratch-hygiene.cjs" \
         "$ROOT/tests/opencode-config-sim.sh" \
         "$ROOT/tests/figma-rest-sim.sh" \
         "$ROOT/tests/external-screenshots-sim.sh" \
         "$ROOT/tests/figma-node-slim-fixtures.mjs" \
         "$ROOT/plugins/slim/scripts/slim.cjs" \
         "$ROOT/plugins/slim/types/index.d.ts" \
         "$ROOT/tests/slim-fixtures.mjs" \
         "$ROOT/plugins/band/.claude-plugin/plugin.json" \
         "$ROOT/plugins/band/hooks/hooks.json" \
         "$ROOT/plugins/band/hooks/mods/register.tsx" \
         "$ROOT/plugins/band/types/index.d.ts" \
         "$ROOT/plugins/band/README.md" \
         "$ROOT/plugins/base/.claude-plugin/plugin.json" \
         "$ROOT/plugins/base/hooks/hooks.json" \
         "$ROOT/plugins/base/hooks/mods/register.ts" \
         "$ROOT/plugins/base/types/index.d.ts" \
         "$ROOT/plugins/base/README.md" \
         "$ROOT/plugins/base/ARCHITECTURE.md" \
         "$ROOT/plugins/base/scripts/doctor.cjs" \
         "$ROOT/plugins/base/scripts/worktree-setup.sh" \
         "$ROOT/plugins/base/scripts/review-scope.sh" \
         "$ROOT/plugins/base/hooks/mods/doctor.ts" \
         "$ROOT/plugins/base/skills/commit/SKILL.md" \
         "$ROOT/plugins/base/skills/pre-commit-review/SKILL.md" \
         "$ROOT/plugins/base/skills/save-task-context/SKILL.md" \
         "$ROOT/plugins/base/skills/report-plugin-issue/SKILL.md" \
         "$ROOT/plugins/base/skills/worktree/SKILL.md" \
         "$ROOT/tests/base-doctor-sim.sh" \
         "$ROOT/tests/base-scripts-sim.sh" \
         "$ROOT/tests/base-review-flow-sim.sh" \
         "$ROOT/plugins/base/scripts/qa-stores.cjs" \
         "$ROOT/tests/base-qa-stores-sim.sh" \
         "$ROOT/plugins/base/scripts/shopify-validate.cjs" \
         "$ROOT/plugins/base/scripts/edit-delegation.cjs" \
         "$ROOT/tests/base-shopify-validate-sim.sh" \
         "$ROOT/plugins/base/scripts/clipboard.sh" \
         "$ROOT/tests/base-clipboard-sim.sh" \
         "$ROOT/plugins/fe/.claude-plugin/plugin.json" \
         "$ROOT/plugins/fe/hooks/hooks.json" \
         "$ROOT/plugins/fe/hooks/mods/register.ts" \
         "$ROOT/plugins/fe/types/index.d.ts" \
         "$ROOT/plugins/fe/README.md" \
         "$ROOT/plugins/fe/ARCHITECTURE.md" \
         "$ROOT/plugins/fe/scripts/doctor.cjs" \
         "$ROOT/plugins/fe/hooks/mods/session.ts" \
         "$ROOT/plugins/fe/hooks/mods/doctor.ts" \
         "$ROOT/tests/fe-doctor-sim.sh" \
         "$ROOT/plugins/fe/scripts/_shopify-common.sh" \
         "$ROOT/tests/fe-scripts-sim.sh" \
         "$ROOT/plugins/be/scripts/shopify-docs.cjs" \
         "$ROOT/tests/be-shopify-docs-sim.sh" \
         "$ROOT/scripts/bump-version.cjs"; do
  if [ -f "$f" ]; then ok; else bad "exists-${f#$ROOT/}" "missing"; fi
done

# Both entry scripts are documented as `./scripts/<name>.sh`, so the mode bit git carries is part
# of the packaging: a lost +x turns a documented install command into "permission denied". The
# profile probe, the attachment fetcher and the Figma REST fallback are here because all three are
# documented as by-hand diagnostics (README, FND_PROFILE; the preflight `--check` rows) — every
# wiring already runs them through `bash`, so the bit is a convenience, not the contract. base's
# /base:worktree runs worktree-setup.sh by path, and /base-doctor's scripts row fails on a lost bit.
for f in "$ROOT/scripts/install.sh" "$ROOT/scripts/bootstrap.sh" "$ROOT/scripts/bump-version.cjs" \
         "$PLUGIN_DIR/scripts/project-profile.sh" "$PLUGIN_DIR/scripts/jira-attachments.sh" \
         "$PLUGIN_DIR/scripts/external-screenshots.sh" "$PLUGIN_DIR/scripts/figma-rest.sh" \
         "$ROOT/plugins/base/scripts/worktree-setup.sh" "$ROOT/plugins/base/scripts/jira-attachments.sh" \
         "$ROOT/plugins/base/scripts/external-screenshots.sh" "$ROOT/plugins/base/scripts/figma-rest.sh" \
         "$ROOT/plugins/base/scripts/review-scope.sh" "$ROOT/plugins/base/scripts/clipboard.sh"; do
  if [ -x "$f" ]; then ok; else bad "executable-${f#$ROOT/}" "not executable — './${f#$ROOT/}' would fail"; fi
done
# A team plugin's skills and its doctor run its scripts by path: fe's named ones keep their bit, and
# in every team plugin each scripts/*.sh does too (a `_`-prefixed one is sourced, not run). A plugin
# whose scripts/ holds only the doctor's .cjs passes on the doctor being there.
fe_executables="theme-json.sh create-preview-theme.sh session-theme.sh shopify-admin-gql.sh project-profile.sh worktree-theme.sh"
for n in $fe_executables; do
  f="$ROOT/plugins/fe/scripts/$n"
  if [ -x "$f" ]; then ok; else bad "executable-plugins/fe/scripts/$n" "missing or not executable"; fi
done
for p in fe qa be pm; do
  if [ -f "$ROOT/plugins/$p/scripts/doctor.cjs" ]; then ok
  else bad "$p-scripts-doctor" "plugins/$p/scripts/doctor.cjs missing"; fi
  for f in "$ROOT/plugins/$p"/scripts/*.sh; do
    [ -e "$f" ] || continue
    case "${f##*/}" in _*) continue ;; esac
    if [ -x "$f" ]; then ok; else bad "$p-scripts-exec-${f##*/}" "${f#$ROOT/} not executable"; fi
  done
done

CANON_VERSION="$(jval "$CANON" version)"
case "$CANON_VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ok ;;
  *) bad canon-version "canonical version not semver: '$CANON_VERSION'" ;;
esac

# the README carries the same stamp bump-version.cjs owns; a drift here documents a release
# that never happened
README_VER="$(grep -o 'fnd v[0-9][0-9.]*' "$ROOT/README.md" 2>/dev/null | head -1 | sed 's/^fnd v//')"
if [ -n "$README_VER" ]; then
  if [ "$README_VER" = "$CANON_VERSION" ]; then ok
  else bad readme-version "README 'fnd v$README_VER' != canonical '$CANON_VERSION'"; fi
else
  bad readme-version "no 'fnd v<semver>' marker in README.md — bump-version.cjs would skip it"
fi

# ------------------------------------------- every host manifest: parse, name, version --
found_hosts=0
for d in "$PLUGIN_DIR"/.*-plugin; do
  [ -d "$d" ] || continue
  m="$d/plugin.json"
  host="$(basename "$d")"
  [ -f "$m" ] || { bad "manifest-$host" "no plugin.json in $host"; continue; }
  found_hosts=$((found_hosts + 1))
  if parses "$m"; then ok; else bad "parse-$host" "not valid JSON"; continue; fi
  n="$(jval "$m" name)"
  if [ "$n" = fnd ]; then ok; else bad "name-$host" "name is '$n', want 'fnd'"; fi
  v="$(jval "$m" version)"
  if [ "$v" = "$CANON_VERSION" ]; then ok
  else bad "version-$host" "version '$v' != canonical '$CANON_VERSION'"; fi
done
if [ "$found_hosts" -ge 3 ]; then ok
else bad host-manifest-count "found $found_hosts host manifests, want canonical + Cursor + Codex"; fi

# ------------------------------------------------- root marketplaces resolve to a plugin --
for mk in "$ROOT"/.*-plugin/marketplace.json; do
  [ -f "$mk" ] || continue
  label="$(basename "$(dirname "$mk")")"
  if parses "$mk"; then ok; else bad "parse-marketplace-$label" "not valid JSON"; continue; fi
  rows="$(jsources "$mk")"
  if [ -n "$rows" ]; then ok; else bad "marketplace-$label" "no plugin entries"; continue; fi
  saw_fnd=no; listed=""
  while IFS="$(printf '\t')" read -r name src; do
    [ -n "$name" ] || continue
    [ "$name" = fnd ] && saw_fnd=yes
    listed="$listed $name"
    case "$src" in
      /*|*..*) bad "source-$label-$name" "source must be relative and free of '..': '$src'" ;;
      *) ok ;;
    esac
    target="$ROOT/${src#./}"
    if [ -d "$target" ]; then ok; else bad "source-$label-$name" "source dir does not exist: '$src'"; continue; fi
    # a marketplace source is only installable if the dir carries a manifest for SOME host
    if ls "$target"/.*-plugin/plugin.json >/dev/null 2>&1; then ok
    else bad "source-$label-$name" "no */plugin.json under '$src'"; fi
    # one broken entry breaks the whole marketplace sync, and CI has no claude binary to run
    # `plugin validate`, so every entry's packaging is parsed here
    ver0=""
    for m in "$target"/.*-plugin/plugin.json; do
      [ -f "$m" ] || continue
      h="$(basename "$(dirname "$m")")"
      if parses "$m"; then ok; else bad "entry-$label-$name-parse-$h" "$src/$h/plugin.json is not valid JSON"; continue; fi
      n="$(jval "$m" name)"
      if [ "$n" = "$name" ]; then ok; else bad "entry-$label-$name-name-$h" "$h manifest name '$n' != marketplace entry '$name'"; fi
      v="$(jval "$m" version)"
      case "$v" in
        [0-9]*.[0-9]*.[0-9]*) ok ;;
        *) bad "entry-$label-$name-version-$h" "$h manifest version not semver: '$v'" ;;
      esac
      if [ -z "$ver0" ]; then ver0="$v"
      elif [ "$v" = "$ver0" ]; then ok
      else bad "entry-$label-$name-version-sync" "$h manifest version '$v' != '$ver0'"; fi
    done
    hj="$target/hooks/hooks.json"
    if [ -f "$hj" ]; then
      if miss="$(missing_modules "$hj")"; then ok
      else bad "entry-$label-$name-hooks" "$src/hooks/hooks.json is not valid JSON"; continue; fi
      if [ -z "$miss" ]; then ok
      else bad "entry-$label-$name-modules" "hooks.json lists missing module(s): $(printf '%s' "$miss" | tr '\n' ' ')"; fi
    fi
    # fnd's marker is checked above together with its install.sh stamp
    if [ "$name" != fnd ] && [ -f "$target/.claude-plugin/plugin.json" ]; then
      want="$(jval "$target/.claude-plugin/plugin.json" version)"
      for r in "$ROOT/README.md" "$target/README.md"; do
        [ -f "$r" ] || continue
        for got in $(grep -oE "(^|[^A-Za-z0-9_])$name v[0-9]+\.[0-9]+\.[0-9]+" "$r" | sed "s/.*$name v//" | sort -u); do
          if [ "$got" = "$want" ]; then ok
          else bad "entry-$name-readme-version" "${r#$ROOT/} says '$name v$got', manifest says '$want'"; fi
        done
      done
    fi
  done <<EOF
$rows
EOF
  if [ "$saw_fnd" = yes ]; then ok; else bad "marketplace-$label" "no 'fnd' plugin entry"; fi
  # which plugins each host lists is a decision, not an accident: slim, band, base and the team plugins
  # (fe, qa, be, pm) are Claude Code only
  case "$label" in
    .claude-plugin) want_list=" fnd slim band base fe qa be pm" ;;
    .cursor-plugin) want_list=" fnd" ;;
    *) want_list="$listed" ;;
  esac
  if [ "$listed" = "$want_list" ]; then ok
  else bad "marketplace-$label-plugins" "lists '$listed', want '$want_list'"; fi
done

# slim's release marker is required, not only compared where present
if grep -qE 'slim v[0-9]+\.[0-9]+\.[0-9]+' "$ROOT/plugins/slim/README.md" 2>/dev/null; then ok
else bad slim-readme-marker "plugins/slim/README.md has no 'slim v<semver>' release marker"; fi
if grep -qE 'band v[0-9]+\.[0-9]+\.[0-9]+' "$ROOT/plugins/band/README.md" 2>/dev/null; then ok
else bad band-readme-marker "plugins/band/README.md has no 'band v<semver>' release marker"; fi
if grep -qE 'base v[0-9]+\.[0-9]+\.[0-9]+' "$ROOT/plugins/base/README.md" 2>/dev/null; then ok
else bad base-readme-marker "plugins/base/README.md has no 'base v<semver>' release marker"; fi
for p in fe qa be pm; do
  if grep -qE "(^|[^A-Za-z0-9_])$p v[0-9]+\.[0-9]+\.[0-9]+" "$ROOT/plugins/$p/README.md" 2>/dev/null; then ok
  else bad "$p-readme-marker" "plugins/$p/README.md has no '$p v<semver>' release marker"; fi
done

# --------------------------------------------------------- Cursor manifest pointers --
if [ -f "$CURSOR_MANIFEST" ]; then
  # skills/ is auto-discovered but pinned explicitly so the canonical dir is never
  # shadowed by a host default; agents point at the generated per-host tree (M4). Nothing
  # sitting at its auto-discovered default (mcp.json) is re-declared — an unvalidated key
  # in a 2.5 manifest is a load-time risk with no upside.
  for pair in "skills:skills/" "agents:agents-cursor/" "hooks:hooks/hooks-cursor.json"; do
    key="${pair%%:*}"; want="${pair#*:}"
    got="$(jval "$CURSOR_MANIFEST" "$key")"
    if [ "$got" = "$want" ]; then ok; else bad "cursor-$key" "'$got' != '$want'"; fi
    case "$got" in
      /*|*..*) bad "cursor-$key" "pointer must be relative and free of '..': '$got'" ;;
      *) ok ;;
    esac
  done
  # the pointed-at agents tree is generated in M4 and the wiring files in M5/M6; only the
  # canonical skills dir has to be real today
  if [ -d "$PLUGIN_DIR/skills" ]; then ok; else bad cursor-skills-dir "plugins/fnd/skills missing"; fi

  for k in displayName description license; do
    if [ -n "$(jval "$CURSOR_MANIFEST" "$k")" ]; then ok; else bad "cursor-$k" "empty or absent"; fi
  done
  for k in author.name author.email; do
    a="$(jval "$CURSOR_MANIFEST" "$k")"
    c="$(jval "$CANON" "$k")"
    if [ "$a" = "$c" ]; then ok; else bad "cursor-$k" "'$a' != canonical '$c'"; fi
  done
  # Cursor gets its MCP list from the generated mcp.json — the canonical server list must
  # not be duplicated into a second hand-edited home
  if [ -z "$(jval "$CURSOR_MANIFEST" mcpServers)" ]; then ok
  else bad cursor-mcpservers "mcpServers duplicated into the Cursor manifest"; fi
  if [ -z "$(jval "$CURSOR_MANIFEST" mcp)" ]; then ok
  else bad cursor-mcp-key "mcp/ is auto-discovered — do not re-declare it in the manifest"; fi
fi

# ---------------------------------------------------------- Codex manifest pointers --
if [ -f "$CODEX_MANIFEST" ]; then
  # Codex loads skills, hook wiring and MCP servers through path pointers; the wiring and
  # MCP files themselves are generated in M5/M6, so only the paths are asserted today.
  for pair in "skills:./skills/" "hooks:./hooks/hooks-codex.json" "mcpServers:./mcp-codex.json"; do
    key="${pair%%:*}"; want="${pair#*:}"
    got="$(jval "$CODEX_MANIFEST" "$key")"
    if [ "$got" = "$want" ]; then ok; else bad "codex-$key" "'$got' != '$want'"; fi
    case "$got" in
      /*|~*|*..*) bad "codex-$key" "pointer must be relative and free of '..': '$got'" ;;
      *) ok ;;
    esac
  done
  # a copied inline `hooks` / `mcpServers` block would be silently ignored by the pointer
  # loader, and would fork the canonical server list into a second hand-edited home
  for k in skills hooks mcpServers; do
    case "$(jval "$CODEX_MANIFEST" "$k")" in
      "[object Object]") bad "codex-$k" "pointer is an inline object, want a path string" ;;
      *) ok ;;
    esac
  done
  if [ -d "$PLUGIN_DIR/skills" ]; then ok; else bad codex-skills-dir "plugins/fnd/skills missing"; fi
  # A per-host generated file may not squat on a CLAUDE CODE component path. `.mcp.json` at the
  # plugin root is one: Claude Code's loader reads it in addition to the canonical manifest's
  # mcpServers block, so a Codex-targeted file would quietly change what Claude Code loads.
  if [ -e "$PLUGIN_DIR/.mcp.json" ]; then
    bad codex-mcp-collision "plugins/fnd/.mcp.json collides with Claude Code's own plugin MCP component"
  else ok; fi

  if [ -n "$(jval "$CODEX_MANIFEST" description)" ]; then ok; else bad codex-description "empty or absent"; fi
  for k in author.name author.email license; do
    a="$(jval "$CODEX_MANIFEST" "$k")"
    c="$(jval "$CANON" "$k")"
    if [ "$a" = "$c" ]; then ok; else bad "codex-$k" "'$a' != canonical '$c'"; fi
  done

  # interface block: what the /plugins browser shows and the prompts it seeds
  if [ -n "$(jval "$CODEX_MANIFEST" interface.displayName)" ]; then ok
  else bad codex-interface-displayname "empty or absent"; fi
  # Codex parses ONLY `defaultPrompt` (string or string array); a pluralised key is accepted by
  # JSON and then silently ignored, so the typo has to fail here rather than at a user's prompt bar.
  if [ -z "$(jval "$CODEX_MANIFEST" interface.defaultPrompts.length)" ] \
    && [ -z "$(jval "$CODEX_MANIFEST" interface.defaultPrompts)" ]; then ok
  else bad codex-interface-prompts-key "undocumented 'interface.defaultPrompts' — the key Codex reads is 'defaultPrompt'"; fi
  n_prompts="$(jval "$CODEX_MANIFEST" interface.defaultPrompt.length)"
  case "$n_prompts" in
    [2-9]|[1-9][0-9]) ok ;;
    *) bad codex-interface-prompts "want 2+ defaultPrompt entries, got '$n_prompts'" ;;
  esac
  i=0
  while [ "$i" -lt "${n_prompts:-0}" ]; do
    p="$(jval "$CODEX_MANIFEST" "interface.defaultPrompt.$i")"
    i=$((i + 1))
    # Codex invokes skills as `$name`, not Claude Code's `/name`
    case "$p" in
      \$[a-z0-9-]*) ok ;;
      *) bad "codex-interface-prompt-$i" "must start with \$skill-name: '$p'"; continue ;;
    esac
    s="${p#$}"; s="${s%% *}"
    if [ -f "$PLUGIN_DIR/skills/$s/SKILL.md" ]; then ok
    else bad "codex-interface-prompt-$i" "unknown skill '$s'"; fi
  done
fi

# ------------------------------------ every session convention reaches every host --
# plugins/fnd/hooks/*.md IS the set of session conventions, and each host delivers it from its own
# hardcoded wiring — except OpenCode, whose paste is derived from the directory itself. Without
# this row a new convention file reaches OpenCode alone, and a stray .md dropped into hooks/
# reaches OpenCode users as an instruction nobody wired.
# A `*-claude.md` file is the Claude Code variant of the convention of the same stem and has no rule.
# Two files are the exception on Cursor only: the shim injects them where the workspace says so
# (store credentials; Foundation markers) instead of shipping them as always-applied rules —
# gen-host-adapters.cjs's RULE_EXEMPT_HOOKS is the same pair.
# The two shell wirings hold the composition one hop away: each SessionStart command spawns
# hooks/session-start.sh and that script names the conventions, so both halves of the trail are
# asserted — a wiring that stopped spawning the script, or a script that stopped naming a file,
# is the same silent loss as an unwired convention was before the split.
SS_SCRIPT="$PLUGIN_DIR/hooks/session-start.sh"
if [ -f "$SS_SCRIPT" ]; then ok
else bad session-start-script "hooks/session-start.sh missing — both shell wirings spawn it"; fi
if grep -qF 'hooks/session-start.sh' "$CANON"; then ok
else bad session-start-claude "the canonical manifest's SessionStart command does not spawn hooks/session-start.sh"; fi
if [ -f "$PLUGIN_DIR/hooks/hooks-codex.json" ]; then
  if grep -qF 'hooks/session-start.sh' "$PLUGIN_DIR/hooks/hooks-codex.json"; then ok
  else bad session-start-codex "hooks-codex.json's SessionStart command does not spawn hooks/session-start.sh"; fi
fi
CURSOR_SHIM_INJECTED="store-access comment-discipline-foundation"
# The conventions the script cats through `for f in … ; do cat "$root/hooks/$f.md"` — a runtime
# path, so the file name never appears literally and the census has to read the loop's word list.
# Indented: the composition sits inside the function whose output the Claude host gets as JSON.
SS_LOOP_NAMES="$(sed -n 's/^[[:space:]]*for f in \(.*\); do$/\1/p' "$SS_SCRIPT" | tr '\n' ' ')"
for f in "$PLUGIN_DIR"/hooks/*.md; do
  [ -f "$f" ] || continue
  n="$(basename "$f" .md)"
  # The full referenced path, or a whole word of the `for f in …` list — never a bare substring:
  # `comment-discipline` matches inside the `comment-discipline-foundation.md` line, so a deleted
  # plain-convention `cat` would otherwise still read as present.
  named=0
  grep -qF "hooks/$n.md" "$SS_SCRIPT" && named=1
  case " $SS_LOOP_NAMES " in *" $n "*) named=1 ;; esac
  if [ "$named" -eq 1 ]; then ok
  else bad "convention-shell-$n" "hooks/$n.md is named nowhere in hooks/session-start.sh — the script both shell wirings spawn"; fi
  case " $CURSOR_SHIM_INJECTED " in *" $n "*) continue ;; esac
  # a `*-claude.md` variant reaches Claude Code alone; Cursor keeps the plain stem's rule
  case "$n" in *-claude)
    if [ -f "$PLUGIN_DIR/hooks/${n%-claude}.md" ]; then ok
    else bad "convention-variant-$n" "hooks/$n.md is a Claude Code variant of hooks/${n%-claude}.md, which does not exist"; fi
    continue ;;
  esac
  if [ -f "$PLUGIN_DIR/rules/fnd-$n.mdc" ]; then ok
  else bad "convention-cursor-$n" "no rules/fnd-$n.mdc — hooks/$n.md never reaches a Cursor session"; fi
done

# --------------------------- the detection-gated pair, held equal across its three literal homes --
# One pair of conventions is injected on detection instead of shipped statically, and THREE
# literals say so independently: gen-host-adapters.cjs's RULE_EXEMPT_HOOKS (no Cursor rule),
# opencode-config.cjs's ADAPTER_INJECTED (kept out of the `instructions` paste) and the list
# above. A name in only two of them is a convention delivered twice on one host and never on
# another — and each name has to be reachable in the two adapters that inject it, or the
# exemption is simply a deletion.
RULE_EXEMPT_JS="$(grep -oE 'const RULE_EXEMPT_HOOKS = \[[^]]*\]' "$PLUGIN_DIR/scripts/gen-host-adapters.cjs" \
  | grep -oE "'[A-Za-z0-9._-]+'" | tr -d "'" | sort | tr '\n' ' ')"
ADAPTER_INJ_JS="$(grep -oE 'const ADAPTER_INJECTED = new Set\(\[[^]]*\]' "$PLUGIN_DIR/scripts/opencode-config.cjs" \
  | grep -oE "'[A-Za-z0-9._-]+'" | tr -d "'" | sed 's/\.md$//' | sort | tr '\n' ' ')"
SHIM_INJ_LIST="$(printf '%s\n' $CURSOR_SHIM_INJECTED | sort | tr '\n' ' ')"
if [ -n "$RULE_EXEMPT_JS" ] && [ "$RULE_EXEMPT_JS" = "$SHIM_INJ_LIST" ] && [ "$ADAPTER_INJ_JS" = "$SHIM_INJ_LIST" ]; then ok
else bad detection-gated-set "gen-host-adapters='$RULE_EXEMPT_JS' opencode-config='$ADAPTER_INJ_JS' suite='$SHIM_INJ_LIST'"; fi
for n in $SHIM_INJ_LIST; do
  for a in opencode/fnd-plugin.js hooks/cursor-shim.cjs; do
    if grep -qF "$n.md" "$PLUGIN_DIR/$a"; then ok
    else bad "detection-gated-${a##*/}-$n" "$n.md is detection-gated but $a never injects it"; fi
  done
done

# ------------------------------------ the project-layer allowlist, mirrored into two bash readers --
# scripts/env-file.cjs's PROJECT_OK is the class boundary a client repo's committed
# `.claude/domaine.env` is read through, and the two shell readers of the same dialect
# (scripts/_shopify-common.sh's domaine_env(), hooks/spill-access.sh's env_get()) carry that list
# BY HAND — env-file.cjs says so in a comment nothing ran until here. A key added to one copy and
# not the others is a switch that reaches Node from a project file and not bash, silently.
PROJECT_OK_JS="$("$NODE_BIN" -e '
  const s = require(process.argv[1]).PROJECT_OK;
  process.stdout.write([...s].sort().join(" "));
' "$PLUGIN_DIR/scripts/env-file.cjs" 2>/dev/null)"
if [ -n "$PROJECT_OK_JS" ]; then ok
else bad project-ok-read "cannot read PROJECT_OK out of scripts/env-file.cjs"; fi
for m in scripts/_shopify-common.sh hooks/spill-access.sh; do
  arm="$(grep -oE 'FND_LEAN\|[A-Z0-9_|]+' "$PLUGIN_DIR/$m" | head -1)"
  got="$(printf '%s' "$arm" | tr '|' '\n' | sort | tr '\n' ' ')"
  got="${got% }"
  if [ "$got" = "$PROJECT_OK_JS" ]; then ok
  else bad "project-ok-mirror-${m##*/}" "$m's case list is not env-file.cjs's PROJECT_OK: '$got' vs '$PROJECT_OK_JS'"; fi
done

# --------------------------------------- one dotenv dialect for every bundled shell script --
# The reader lives in _shopify-common.sh and the callers source it. A second definition is a second
# dialect: the CRLF, quoted-value and trailing-comment bugs the shared one was written to fix come
# back in the copy, and only the script holding the copy would ever say so.
dv_homes="$(grep -l '^dotenv_value() {' "$PLUGIN_DIR"/scripts/*.sh 2>/dev/null \
  | sed "s|^$PLUGIN_DIR/scripts/||" | sort | tr '\n' ' ')"
if [ "$dv_homes" = "_shopify-common.sh " ]; then ok
else bad dotenv-value-home "dotenv_value() is defined in '${dv_homes:-nothing}' — want _shopify-common.sh alone"; fi

# ------------------------------------------- smoke-test skill wired to what it verifies --
# The post-install exercise names things that live elsewhere: its reference file, the canonical
# MCP server list, and the fixture its compression row runs on. Each of those can move without
# the skill noticing, and a smoke test that probes a server the plugin no longer ships (or skips
# one it just added) reports a green install that was never checked.
SMOKE_SKILL="$PLUGIN_DIR/skills/smoke-test/SKILL.md"
SMOKE_REF="$PLUGIN_DIR/references/smoke-test-checks.md"
if [ -f "$SMOKE_SKILL" ]; then
  if [ -f "$SMOKE_REF" ]; then ok; else bad smoke-reference "references/smoke-test-checks.md missing"; fi
  if grep -qF 'references/smoke-test-checks.md' "$SMOKE_SKILL"; then ok
  else bad smoke-reference-link "smoke-test/SKILL.md does not read references/smoke-test-checks.md"; fi

  if [ -f "$SMOKE_REF" ]; then
    for s in $("$NODE_BIN" -e '
      const m = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
      process.stdout.write(Object.keys(m.mcpServers || {}).join("\n"));
    ' "$CANON" 2>/dev/null); do
      if grep -qF "\`$s\`" "$SMOKE_REF"; then ok
      else bad "smoke-mcp-$s" "no cheap-call row for MCP server '$s' in smoke-test-checks.md"; fi
    done
    # the compression row runs a real bundled fixture — a renamed fixture would make it unrunnable
    fx="$(grep -o 'tests/fixtures/[A-Za-z0-9._-]*' "$SMOKE_REF" | head -1)"
    if [ -n "$fx" ] && [ -f "$ROOT/$fx" ]; then ok
    else bad smoke-fixture "smoke-test-checks.md names a fixture that does not exist: '${fx:-none}'"; fi
  fi
fi

# ------------------------------- Cursor marketplace mirrors the Claude one's identity --
CM="$ROOT/.cursor-plugin/marketplace.json"
CLM="$ROOT/.claude-plugin/marketplace.json"
if [ -f "$CM" ] && [ -f "$CLM" ]; then
  for k in name owner.name owner.email; do
    a="$(jval "$CM" "$k")"; b="$(jval "$CLM" "$k")"
    if [ "$a" = "$b" ]; then ok; else bad "marketplace-mirror-$k" "'$a' != '$b'"; fi
  done
fi

# --------------------------------------- the repo conventions have one body, two names --
# Codex reads AGENTS.md, Claude Code reads CLAUDE.md. A symlink keeps them one file: a copy
# would drift, and only the host that read the stale half would ever say so.
if [ -L "$ROOT/AGENTS.md" ] && [ "$(readlink "$ROOT/AGENTS.md")" = "CLAUDE.md" ]; then ok
else bad agents-md "AGENTS.md is not a symlink to CLAUDE.md"; fi
# The index mode is a git fact — a tarball copy has none to check.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  if [ "$(git -C "$ROOT" ls-files -s AGENTS.md 2>/dev/null | cut -d' ' -f1)" = "120000" ]; then ok
  else bad agents-md-mode "AGENTS.md is not committed as a symlink — a clone would get a copy"; fi
fi

# ------------------------- the review agents' core rules ride the project profile (item 1) --
# scripts/project-profile.sh is the ONE place that decides what kind of checkout this is, and
# theme-explorer / change-reviewer sit in hooks/subagent-conventions.sh's EXEMPT list — the word
# reaches them only through their brief or through that probe. Ungated, `protected-core` invents
# findings on a Dawn/Horizon theme; gated wrongly, a Foundation checkout loses the blocker
# silently, so the fail-safe rung ("assume foundation") is asserted too. A second marker list
# inside an agent would be the same detection written twice: `layout/theme.liquid` is the probe's
# own `theme` marker and must appear in neither agent.
if [ -f "$PLUGIN_DIR/scripts/project-profile.sh" ]; then ok
else bad profile-probe "scripts/project-profile.sh missing — the agents' fallback names it"; fi
for a in theme-explorer change-reviewer; do
  f="$PLUGIN_DIR/agents/$a.md"
  if [ ! -f "$f" ]; then bad "profile-agent-$a" "agents/$a.md missing"; continue; fi
  if grep -qF 'foundation|theme|none' "$f"; then ok
  else bad "profile-brief-$a" "agents/$a.md never names the brief's profile: foundation|theme|none"; fi
  if grep -qF 'scripts/project-profile.sh' "$f"; then ok
  else bad "profile-fallback-$a" "agents/$a.md has no project-profile.sh fallback for a brief without a profile"; fi
  if grep -qF 'assume `foundation`' "$f"; then ok
  else bad "profile-failsafe-$a" "agents/$a.md does not fall back to foundation — a Foundation checkout could lose its base rule"; fi
  if grep -qF '`theme` / `none`' "$f"; then ok
  else bad "profile-plain-$a" "agents/$a.md has no theme/none branch — the core rules are still unconditional"; fi
  if grep -qF 'always true' "$f"; then
    bad "profile-invariant-$a" "agents/$a.md still calls a Foundation rule 'always true'"
  else ok; fi
  if grep -qF 'layout/theme.liquid' "$f"; then
    bad "profile-second-list-$a" "agents/$a.md carries its own detection markers — project-profile.sh is the single source"
  else ok; fi
done
# `protected-core` keeps its name and its blocker, scoped to the JS/TS base the vendored
# rules/core.mdc actually protects (the Liquid core is a hand-sync warning, not a blocker).
CR="$PLUGIN_DIR/agents/change-reviewer.md"
if [ -f "$CR" ]; then
  if grep -qF 'protected-core' "$CR" && grep -qF 'src/entry/core/*' "$CR"; then ok
  else bad protected-core-name "change-reviewer.md lost the protected-core finding or its src/entry/core scope"; fi
fi
# Every caller that spawns one of these agents hands the word over, so the probe is a fallback and
# not the normal path — review-flow §2 is the brief contract, the rest are the spawn sites.
for f in references/review-flow.md \
         skills/pre-commit-review/SKILL.md \
         skills/create-pull-request/SKILL.md \
         skills/develop-feature-or-fix/SKILL.md \
         skills/ship/SKILL.md; do
  [ -f "$PLUGIN_DIR/$f" ] || { bad "profile-caller-missing-$f" "missing"; continue; }
  if grep -qF 'foundation|theme|none' "$PLUGIN_DIR/$f"; then ok
  else bad "profile-caller-$f" "$f spawns a profile-gated agent without passing the profile"; fi
  # A caller that restates the old binary rule re-blocks what the agent now returns as a
  # hand-sync warning, at the gate that consumes the agent's rows — passing the profile down
  # is worth nothing if the consumer overrides the severity on the way back.
  if grep -qF '`protected-core` is always a blocker' "$PLUGIN_DIR/$f"; then
    bad "profile-severity-$f" "$f still calls every protected-core row a blocker — it overrides the agent's warning"
  else ok; fi
done

# --------------------------------- the in-session compression report has one route through --
# The readers measure the compression, the HOOK is the only thing that says it out loud, and
# json-slim decides what a refusal is TAGGED with. Three files apart, one promise — a reader that
# stops returning the field, a wiring that stops spawning the relay, or a new refusal tag the whale
# convention never learned all fail the same way: silently, with the figure never reaching the
# developer, which is the blind spot the field exists to close.
TW="$PLUGIN_DIR/references/task-workspace.md"
# the rule every caller cites by name — its absence turns each citation below into a dead pointer
if grep -qF 'Read rule, compression' "$TW"; then ok
else bad compression-rule-home "task-workspace.md holds no 'Read rule, compression' paragraph to cite"; fi
# progress.md grain: one row per step, in the reference AND the session-start context the model
# actually reads — the band digest and the progress pane count rows, so a bundled row hides a step
if grep -qF 'One row = one step' "$TW" && grep -qF 'never two steps in one' "$PLUGIN_DIR/hooks/task-workspace.md"; then ok
else bad progress-row-grain "task-workspace.md (reference + hooks context) lacks the one-row-per-step rule"; fi
for a in jira-reader figma-reader doc-reader; do
  f="$PLUGIN_DIR/agents/$a.md"
  [ -f "$f" ] || { bad "compression-agent-missing-$a" "missing"; continue; }
  # the output contract declares it…
  if grep -q '^compression: ' "$f"; then ok
  else bad "compression-contract-$a" "$a has no 'compression:' field in its output contract"; fi
  # …and says the string is the tool's own line, not a figure the agent rounds for itself: two runs
  # of one read must produce one string, or the field is neither greppable nor comparable
  if grep -q '^compression: .*VERBATIM' "$f"; then ok
  else bad "compression-verbatim-$a" "$a's compression contract does not demand the printed line verbatim"; fi
done
# The route out of a reader's context is the hook, not the skill that spawned it: an ad-hoc reader
# spawn has no skill to relay anything. So the wiring must name the relay…
PTU_AGENT="$(jq -r '.hooks.PostToolUse[] | select(.matcher | test("Agent")) | .hooks[].command' "$CANON" 2>/dev/null)"
case "$PTU_AGENT" in
  *hooks/reader-compression.cjs*) ok ;;
  *) bad compression-hook-wiring "plugin.json wires no PostToolUse Agent hook spawning hooks/reader-compression.cjs" ;;
esac
if [ -f "$PLUGIN_DIR/hooks/reader-compression.cjs" ]; then ok
else bad compression-hook-missing "hooks/reader-compression.cjs does not exist"; fi
# …and the session-start convention must still name a hook's system reminder a LEGITIMATE
# instruction channel: other hooks (mcp-whale) do address the model, and a convention that named
# none would have it refuse them as payload.
UC="$PLUGIN_DIR/hooks/untrusted-content.md"
if grep -qF "hook's own system reminder" "$UC"; then ok
else bad compression-hook-channel "untrusted-content.md never names a hook's system reminder as a real fnd instruction"; fi
# The figure rides systemMessage on EVERY host and the model is never addressed, so neither file may
# ask for it back: a standing "print this line verbatim" is the shape an injected tool result wears.
RCJ="$PLUGIN_DIR/hooks/compression-notice.cjs"
if grep -q "additionalContext" "$RCJ"; then bad compression-hook-one-channel "hooks/compression-notice.cjs still knows an additionalContext surface"; else ok; fi
if grep -qE "print (it|this line)|repeat .*verbatim|next tool call" "$RCJ"; then bad compression-hook-no-instruction "hooks/compression-notice.cjs still instructs the model"; else ok; fi
for f in "$UC" "$PLUGIN_DIR/rules/fnd-untrusted-content.mdc"; do
  if tr "\n" " " < "$f" | grep -qE "print it before your next tool call"; then
    bad "compression-hook-no-instruction-$(basename "$f")" "$(basename "$f") still asks the model to print a compression figure"
  else ok; fi
done
# The grammars are what gates a relay at all — an empty list would relay nothing and say nothing.
RELAYED="$(sed -n 's/.*new RegExp(`^\([a-z][a-z-]*\):.*/\1/p' "$RCJ" | sort -u)"
if [ -n "$RELAYED" ]; then ok
else bad compression-hook-channel-line "no compressor grammar found in hooks/compression-notice.cjs"; fi
# A background spawn never answers the Agent tool with its return — it arrives as a task
# notification, i.e. a prompt — so the relay has a second half on UserPromptSubmit, and the
# wiring's short-circuit must count it, or turning the other three halves off silences it.
if [ -f "$PLUGIN_DIR/hooks/reader-notification.cjs" ]; then ok
else bad compression-notification-missing "hooks/reader-notification.cjs does not exist"; fi
case "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' "$CANON" 2>/dev/null)" in
  *'FND_READER_COMPRESSION'*'user-prompt.cjs'*) ok ;;
  *) bad compression-notification-gate "the UserPromptSubmit wiring does not count FND_READER_COMPRESSION in its short-circuit" ;;
esac
# The whale convention is read by a model that has only it — so it must name every bracketed tag
# json-slim can answer `--stats` with, or an unrecognised one reads as a failure and is re-run raw
# (the memo exists to stop exactly that). Derived from the CLI, never from a second list.
WHALE="$PLUGIN_DIR/hooks/mcp-whale.md"
for tag in $(grep -o "statsRefusal([^,]*, '[^']*')" "$PLUGIN_DIR/scripts/json-slim.cjs" \
             | sed "s/.*, '//; s/')$//" | tr ' ' '~' | sort -u); do
  human="$(printf '%s' "$tag" | tr '~' ' ')"
  if grep -qF "[$human]" "$WHALE"; then ok
  else bad "compression-tag-$tag" "hooks/mcp-whale.md never names json-slim's '[$human]' refusal tag"; fi
  # README's switch table is where a developer looks the same tag up
  if grep -qF "[$human]" "$ROOT/README.md"; then ok
  else bad "compression-tag-readme-$tag" "README does not document json-slim's '[$human]' refusal tag"; fi
done

# ------------------------------------------------ Claude Code hooks module (mods) wiring --
# hooks/hooks.json is Claude Code's function-hooks file: `modules`, plus classic `hooks` whose every entry runs a
# `${CLAUDE_PLUGIN_ROOT}/hooks/*.cjs` that exists (the command hooks hooks-sim.sh drives); anything else would be
# an untested hook wiring, and a module path that moved fails the whole module load.
for MODS_JSON in "$ROOT"/plugins/*/hooks/hooks.json; do
  [ -f "$MODS_JSON" ] || continue
  name="$(basename "$(dirname "$(dirname "$MODS_JSON")")")"
  id=mods-hooks-json; [ "$name" = fnd ] || id="mods-hooks-json-$name"
  mods_check="$("$NODE_BIN" -e '
    const fs = require("fs"), path = require("path");
    let m;
    try { m = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { console.log("unparseable: " + e.message); process.exit(0); }
    const keys = Object.keys(m || {});
    if (keys[0] !== "modules" || keys.some((k) => k !== "modules" && k !== "hooks")) { console.log("keys " + JSON.stringify(keys) + " != [\"modules\"(,\"hooks\")]"); process.exit(0); }
    for (const [ev, groups] of Object.entries(m.hooks || {})) for (const g of [].concat(groups)) for (const h of [].concat((g || {}).hooks)) {
      const f = /^node "\$\{CLAUDE_PLUGIN_ROOT\}\/(hooks\/[\w.-]+\.cjs)"( |$)/.exec((h || {}).command || "");
      if (!h || h.type !== "command" || !f) { console.log(ev + ": not a node ${CLAUDE_PLUGIN_ROOT}/hooks/*.cjs command: " + JSON.stringify(h)); process.exit(0); }
      if (!fs.existsSync(path.join(path.dirname(process.argv[1]), "..", f[1]))) { console.log(ev + ": command hook script missing: " + f[1]); process.exit(0); }
    }
    if (!Array.isArray(m.modules) || !m.modules.length) { console.log("modules is not a non-empty list"); process.exit(0); }
    for (const p of m.modules) {
      if (typeof p !== "string" || p.startsWith("/") || p.includes("..")) { console.log("module path must be relative, no ..: " + p); process.exit(0); }
      if (!fs.existsSync(path.join(path.dirname(process.argv[1]), p))) { console.log("module missing: " + p); process.exit(0); }
    }
  ' "$MODS_JSON" 2>&1)"
  if [ -z "$mods_check" ]; then ok; else bad "$id" "plugins/$name/hooks/hooks.json: $mods_check"; fi
done
# validate --strict holds every $.state key to this contract, so a manifest pointing at nothing
# would make the module fail its own validation
MODS_TYPES="$(jval "$CANON" types)"
if [ -n "$MODS_TYPES" ] && [ -f "$PLUGIN_DIR/$MODS_TYPES" ]; then ok
else bad mods-types "plugin.json types '$MODS_TYPES' does not name an existing file"; fi
for m in "$ROOT"/plugins/*/.claude-plugin/plugin.json; do
  d="$(dirname "$(dirname "$m")")"; name="$(basename "$d")"
  [ "$name" = fnd ] && continue
  t="$(jval "$m" types)"
  [ -n "$t" ] || continue
  if [ -f "$d/$t" ]; then ok
  else bad "mods-types-$name" "plugins/$name plugin.json types '$t' does not name an existing file"; fi
done
# Cursor and Codex read their own wiring files; naming the Claude-only modules file would hand them
# a format they do not parse
for m in "$CURSOR_MANIFEST" "$CODEX_MANIFEST"; do
  [ -f "$m" ] || continue
  if grep -qF 'hooks/hooks.json' "$m"; then bad "mods-host-$(basename "$(dirname "$m")")" "$(basename "$(dirname "$m")")/plugin.json names hooks/hooks.json"
  else ok; fi
done
# The mod guard and the classic guard must guard the same five tools: the regex in guard.ts is held
# to the manifest's PreToolUse matcher for scratch-path-guard.cjs, read from the manifest.
GUARD_TS="$PLUGIN_DIR/hooks/mods/fnd/guard.ts"
manifest_re="$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | test("scratch-path-guard\\.cjs"))) | .matcher' "$CANON" 2>/dev/null)"
mod_re="$("$NODE_BIN" -e '
  const src = require("fs").readFileSync(process.argv[1], "utf8");
  const m = /GUARDED_RE\s*=\s*\/(.+)\/[a-z]*\s*$/m.exec(src);
  process.stdout.write(m ? m[1] : "");
' "$GUARD_TS" 2>/dev/null)"
if [ -n "$manifest_re" ] && [ "$mod_re" = "$manifest_re" ]; then ok
else bad mods-guard-regex "guard.ts GUARDED_RE '/$mod_re/' != plugin.json scratch-path-guard matcher '$manifest_re'"; fi

# The mod skips a prompt the classic guard would let through by the same byte gate, so the two
# constants must agree.
PROMPT_TS="$PLUGIN_DIR/hooks/mods/fnd/prompt-slim.ts"
mod_min="$(sed -n 's/^const PROMPT_MIN = \([0-9][0-9]*\).*/\1/p' "$PROMPT_TS" 2>/dev/null)"
pjg_min="$(sed -n 's/^const PROMPT_MIN = \([0-9][0-9]*\).*/\1/p' "$PLUGIN_DIR/hooks/prompt-json-guard.cjs")"
if [ -n "$mod_min" ] && [ "$mod_min" = "$pjg_min" ]; then ok
else bad mods-prompt-min "prompt-slim.ts PROMPT_MIN '$mod_min' != prompt-json-guard.cjs PROMPT_MIN '$pjg_min'"; fi
# A durable prompt spill is a real handle only if the trust rule names its two homes, in the
# convention and in the Cursor rule generated from it.
for f in "$UC" "$PLUGIN_DIR/rules/fnd-untrusted-content.mdc"; do
  if grep -qF '.claude/fnd-tmp/prompt-json/' "$f" && grep -qF '.claude/tasks/<work-id>/tmp/' "$f"; then ok
  else bad "uc-prompt-spill-$(basename "$f")" "$(basename "$f") does not name the prompt spill dirs as real handles"; fi
done

# ------------------------------------------------------------------ band: mods boundary --
# The engine compiles band's modules itself: an npm specifier, a require/import() or a Node/DOM
# global fails there, not here. Tests run under the testing kit, so only the import rule binds them.
BAND_MODS="$ROOT/plugins/band/hooks/mods"
if [ -d "$BAND_MODS" ]; then
  band_check="$("$NODE_BIN" -e '
    const fs = require("fs"), path = require("path");
    const out = [];
    const walk = (d) => { for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p); else if (/\.tsx?$/.test(e.name)) check(p);
    } };
    const check = (p) => {
      const rel = path.relative(process.argv[1], p);
      const src = fs.readFileSync(p, "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|[^:])\/\/.*$/gm, "$1");
      const isTest = /\.test\.tsx?$/.test(p);
      for (const m of src.matchAll(/(?:\bfrom|^\s*import)\s*["\x27]([^"\x27]+)["\x27]/gm)) {
        const spec = m[1];
        if (spec === "claude-code" || spec === "claude-code/testing" || spec.startsWith("./") || spec.startsWith("../")) continue;
        out.push(rel + ": import \x27" + spec + "\x27");
      }
      if (/\brequire\s*\(|\bimport\s*\(/.test(src)) out.push(rel + ": require( / import(");
      if (isTest) return;
      const glob = /(^|[^$.\x27"\w])process\.|\bBuffer\b|\bglobalThis\b|\bwindow\.|\bdocument\./m.exec(src);
      if (glob) out.push(rel + ": Node/DOM global near \x27" + glob[0].trim() + "\x27");
    };
    walk(process.argv[1]);
    process.stdout.write(out.join("\n"));
  ' "$BAND_MODS" 2>&1)"
  if [ -z "$band_check" ]; then ok
  else bad band-mods-imports "$(printf '%s' "$band_check" | head -5 | tr '\n' ';')"; fi

  # band only reads base.*, slim.* and the team plugins' keys: a write to a foreign key fails at run time, never at validate
  band_writes="$("$NODE_BIN" -e '
    const fs = require("fs"), path = require("path");
    const out = [];
    const walk = (d) => { for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) { if (e.name !== "tests") walk(p); }
      else if (/\.tsx?$/.test(e.name) && !/\.test\.tsx?$/.test(e.name)) check(p);
    } };
    const check = (p) => {
      const rel = path.relative(process.argv[1], p);
      const src = fs.readFileSync(p, "utf8");
      const names = [...src.matchAll(/const\s+(\w+)\s*=\s*atom\(\s*\{\s*plugin:\s*["\x27](?:base|slim|fe|qa|be|pm)["\x27]/g)].map((m) => m[1]);
      for (const n of names) {
        if (new RegExp("\\bupdate\\(\\s*\\$\\s*,\\s*" + n + "\\b").test(src)) out.push(rel + ": update($, " + n + ")");
        if (new RegExp("\\$\\.state\\.(set|update|delete)\\(\\s*" + n + "\\b").test(src)) out.push(rel + ": $.state write to " + n);
      }
      if (/\$\.state\.(set|update|delete)\(\s*\{\s*plugin:\s*["\x27](base|slim|fe|qa|be|pm)["\x27]/.test(src)) out.push(rel + ": $.state write to a literal foreign ref");
    };
    walk(process.argv[1]);
    process.stdout.write(out.join("\n"));
  ' "$BAND_MODS" 2>&1)"
  if [ -z "$band_writes" ]; then ok
  else bad band-no-foreign-writes "$(printf '%s' "$band_writes" | head -5 | tr '\n' ';')"; fi

  # band never reads its own info to decide whether to draw
  hit="$(grep -nE "key:[[:space:]]*['\"]info['\"]" "$BAND_MODS/band.tsx" 2>/dev/null)"
  if [ -z "$hit" ]; then ok
  else bad band-no-yield-code "band.tsx: $(printf '%s' "$hit" | head -5 | tr '\n' ';')"; fi

  # band stands without fnd: no fnd atom, fallback, pointer or doc line anywhere in the plugin
  fnd_hits="$(grep -rniE '\bfnd' "$ROOT/plugins/band" 2>/dev/null)"
  if [ -z "$fnd_hits" ]; then ok
  else bad band-no-fnd-refs "$(printf '%s' "$fnd_hits" | sed "s#$ROOT/##" | head -3 | tr '\n' ';')"; fi
  if [ -e "$BAND_MODS/marker.ts" ]; then bad band-no-session-marker "plugins/band/hooks/mods/marker.ts is back"; else ok; fi
else
  bad band-mods-imports "plugins/band/hooks/mods missing"
fi

# ------------------------------------------------------------------ base: packaging + mods boundary --
# base is Claude Code only: no adapter for another host, and slim declared as the dependency its
# readers require.
BASE_P="$ROOT/plugins/base"
BASE_CANON="$BASE_P/.claude-plugin/plugin.json"
for d in .cursor-plugin .codex-plugin opencode agents-cursor agents-codex agents-opencode commands-opencode rules; do
  if [ -e "$BASE_P/$d" ]; then bad "base-claude-only-$d" "plugins/base/$d exists; base ships for Claude Code only"; else ok; fi
done
base_manifest="$("$NODE_BIN" -e '
  const fs = require("fs");
  const out = [];
  let base;
  try { base = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); }
  catch (e) { console.log("unparseable: " + e.message); process.exit(0); }
  if (JSON.stringify(base.dependencies) !== JSON.stringify(["slim"])) out.push("dependencies " + JSON.stringify(base.dependencies) + " != [\"slim\"]");
  if ("hooks" in base) out.push("a classic hooks key: base hooks through its module only");
  const pw = ((base.mcpServers || {}).playwright || {}).args || [];
  const i = pw.indexOf("--output-dir");
  if (i < 0 || pw[i + 1] !== ".claude/base-tmp/playwright") out.push("playwright --output-dir is not .claude/base-tmp/playwright");
  process.stdout.write(out.join("; "));
' "$BASE_CANON" 2>&1)"
if [ -z "$base_manifest" ]; then ok; else bad base-manifest "plugins/base plugin.json: $base_manifest"; fi

# The engine compiles a plugin's modules itself: an npm specifier, a require/import() or a Node/DOM global
# fails there, not here. A plugin writes only its own atoms: a write to another plugin's key fails at run
# time. mods_boundary <mods dir> <foreign plugins as a regex alternation> prints one line per offence.
mods_boundary() {
  "$NODE_BIN" -e '
    const fs = require("fs"), path = require("path");
    const out = [];
    const walk = (d) => { for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p); else if (/\.tsx?$/.test(e.name)) check(p);
    } };
    const check = (p) => {
      const rel = path.relative(process.argv[1], p);
      const src = fs.readFileSync(p, "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|[^:])\/\/.*$/gm, "$1");
      const isTest = /\.test\.tsx?$/.test(p);
      for (const m of src.matchAll(/(?:\bfrom|^\s*import)\s*["\x27]([^"\x27]+)["\x27]/gm)) {
        const spec = m[1];
        if (spec === "claude-code" || spec === "claude-code/testing" || spec.startsWith("./") || spec.startsWith("../")) continue;
        out.push(rel + ": import \x27" + spec + "\x27");
      }
      if (/\brequire\s*\(|\bimport\s*\(/.test(src)) out.push(rel + ": require( / import(");
      if (isTest) return;
      const glob = /(^|[^$.\x27"\w])process\.|\bBuffer\b|\bglobalThis\b|\bwindow\.|\bdocument\./m.exec(src);
      if (glob) out.push(rel + ": Node/DOM global near \x27" + glob[0].trim() + "\x27");
      const names = [...src.matchAll(new RegExp("const\\s+(\\w+)\\s*=\\s*atom\\(\\s*\\{\\s*plugin:\\s*[\"\x27](?:" + process.argv[2] + ")[\"\x27]", "g"))].map((m) => m[1]);
      for (const n of names) {
        if (new RegExp("\\bupdate\\(\\s*\\$\\s*,\\s*" + n + "\\b").test(src)) out.push(rel + ": update($, " + n + ")");
        if (new RegExp("\\$\\.state\\.(set|update|delete)\\(\\s*" + n + "\\b").test(src)) out.push(rel + ": $.state write to " + n);
      }
      if (new RegExp("\\$\\.state\\.(set|update|delete)\\(\\s*\\{\\s*plugin:\\s*[\"\x27](" + process.argv[2] + ")[\"\x27]").test(src)) out.push(rel + ": $.state write to a literal " + process.argv[2] + " ref");
    };
    walk(process.argv[1]);
    process.stdout.write(out.join("\n"));
  ' "$1" "$2" 2>&1
}
BASE_MODS="$BASE_P/hooks/mods"
if [ -d "$BASE_MODS" ]; then
  base_check="$(mods_boundary "$BASE_MODS" 'fnd|slim|band')"
  if [ -z "$base_check" ]; then ok
  else bad base-mods-boundary "$(printf '%s' "$base_check" | head -5 | tr '\n' ';')"; fi
else
  bad base-mods-boundary "plugins/base/hooks/mods missing"
fi
# The contract declares base's keys only; slim's arrive from the laid dependency contract, and a
# second declaration of a dependency's key is a type conflict.
if grep -qE '^[[:space:]]+(slim|band|fnd):[[:space:]]*\{' "$BASE_P/types/index.d.ts"; then
  bad base-types-own-keys "plugins/base/types/index.d.ts declares another plugin's PluginState key"
else ok; fi

# ------------------------------------------- the team plugins: packaging + mods boundary --
# fe, qa, be and pm are Claude Code only and depend on base alone: the engine lays the contracts of
# base and, through it, slim. base owns the MCP servers their skills call, each hooks through its module
# only, writes only its own atoms (never another team plugin's) and declares only its own state key.
TEAM_PLUGINS="fe qa be pm"
for p in $TEAM_PLUGINS; do
  TP="$ROOT/plugins/$p"
  others="$(printf '%s' "$TEAM_PLUGINS" | tr ' ' '\n' | grep -vx "$p" | tr '\n' '|')"
  for f in .claude-plugin/plugin.json hooks/hooks.json hooks/mods/register.ts hooks/mods/session.ts \
           hooks/mods/events.ts hooks/mods/doctor.ts hooks/conventions.cjs hooks/conventions-text.json types/index.d.ts \
           README.md ARCHITECTURE.md .gitignore scripts/doctor.cjs; do
    if [ -f "$TP/$f" ]; then ok; else bad "$p-exists-$f" "plugins/$p/$f missing"; fi
  done
  if [ -f "$ROOT/tests/$p-doctor-sim.sh" ]; then ok; else bad "$p-exists-doctor-sim" "tests/$p-doctor-sim.sh missing"; fi
  for d in .cursor-plugin .codex-plugin opencode agents-cursor agents-codex agents-opencode commands-opencode rules; do
    if [ -e "$TP/$d" ]; then bad "$p-claude-only-$d" "plugins/$p/$d exists; $p ships for Claude Code only"; else ok; fi
  done
  team_manifest="$("$NODE_BIN" -e '
    const out = [];
    const want = process.argv[2];
    let m;
    try { m = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); }
    catch (e) { console.log("unparseable: " + e.message); process.exit(0); }
    if (m.name !== want) out.push("name " + JSON.stringify(m.name) + " != " + JSON.stringify(want));
    if (JSON.stringify(m.dependencies) !== JSON.stringify(["base"])) out.push("dependencies " + JSON.stringify(m.dependencies) + " != [\"base\"]");
    if ("hooks" in m) out.push("a classic hooks key: " + want + " hooks through its module only");
    if ("mcpServers" in m) out.push("an mcpServers key: the servers are base\x27s");
    if (m.types !== "./types/index.d.ts") out.push("types " + JSON.stringify(m.types) + " != \"./types/index.d.ts\"");
    process.stdout.write(out.join("; "));
  ' "$TP/.claude-plugin/plugin.json" "$p" 2>&1)"
  if [ -z "$team_manifest" ]; then ok; else bad "$p-manifest" "plugins/$p plugin.json: $team_manifest"; fi
  if [ -d "$TP/hooks/mods" ]; then
    team_check="$(mods_boundary "$TP/hooks/mods" "${others}base|fnd|slim|band")"
    if [ -z "$team_check" ]; then ok
    else bad "$p-mods-boundary" "$(printf '%s' "$team_check" | head -5 | tr '\n' ';')"; fi
  else
    bad "$p-mods-boundary" "plugins/$p/hooks/mods missing"
  fi
  if grep -qE "^[[:space:]]+(${others}base|slim|band|fnd):[[:space:]]*\{" "$TP/types/index.d.ts" 2>/dev/null; then
    bad "$p-types-own-keys" "plugins/$p/types/index.d.ts declares another plugin's PluginState key"
  else ok; fi
done

# The engine refuses a plugin named after its own chain member: validate passes, the hooks module
# never loads.
for m in "$ROOT"/plugins/*/.claude-plugin/plugin.json; do
  n="$(jval "$m" name)"
  case "$n" in
    core|engine) bad "plugin-name-reserved-$n" "${m#$ROOT/}: '$n' is the engine's own chain member — its hooks module never loads" ;;
    *) ok ;;
  esac
done

# Each load from a folder the developer owns lays every dependency's contract into
# .claude-plugin/types/<dep>/: a committed copy goes stale without anything failing.
if command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  laid="$(git -C "$ROOT" ls-files -- 'plugins/*/.claude-plugin/types/*')"
  if [ -z "$laid" ]; then ok
  else bad laid-contract-tracked "$(printf '%s' "$laid" | head -3 | tr '\n' ';')"; fi
  for m in "$ROOT"/plugins/*/.claude-plugin/plugin.json; do
    pdir="${m%/.claude-plugin/plugin.json}"
    for dep in $("$NODE_BIN" -e '
      try { const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).dependencies;
            if (Array.isArray(d)) process.stdout.write(d.map((x) => typeof x === "string" ? x : x.name).join(" ")); } catch {}
    ' "$m"); do
      p="${pdir#$ROOT/}/.claude-plugin/types/$dep/index.d.ts"
      if git -C "$ROOT" check-ignore -q --no-index "$p"; then ok
      else bad "laid-contract-ignored-${pdir##*/}-$dep" "$p is not gitignored"; fi
    done
  done
fi

# The classic ctx monitor (a node process that cannot read $.state) finds fnd's module marker by this
# file name. Matched in the write and the path build themselves, so a doc
# comment naming the file cannot hold the row green.
WRITE_RE='\$\.fs\.write\(.*fnd-mod-session-'
for pair in "$PLUGIN_DIR/hooks/mods/fnd/marker.ts|$WRITE_RE" \
            "$PLUGIN_DIR/hooks/mod-session.cjs|path\.join\(.*fnd-mod-session-"; do
  f="${pair%%|*}"
  if grep -qE -- "${pair#*|}" "$f" 2>/dev/null; then ok
  else bad "marker-name-${f#$ROOT/}" "${f#$ROOT/} does not build the 'fnd-mod-session-' marker path in code"; fi
done

# ------------------------------------------------------- slim: engines vs delivery + evals --
# The engines are an embeddable library: a file under engines/ that reaches the process, the
# filesystem, the network or a timer is no longer requirable from a plain Node program, so the
# boundary is held here by grep. CONTRACT.md is excluded — its microservice example uses `http` — and so
# is media-backend.cjs, the one file that runs programs; tests/slim-engines.mjs (EL) holds its own row.
SLIM_DIR_P="$ROOT/plugins/slim"
ENGINES="$SLIM_DIR_P/scripts/engines"
for f in "$ENGINES/index.cjs" "$ENGINES/CONTRACT.md" "$ENGINES/html.cjs" "$ENGINES/media.cjs" "$ENGINES/spans.cjs" \
         "$ENGINES/media-backend.cjs" "$ENGINES/package.json" "$ENGINES/NOTICE" "$ENGINES/LICENSE-APACHE" \
         "$ROOT/scripts/pack-engines.cjs" \
         "$ENGINES/figma-nodes.cjs" "$ENGINES/jq.cjs" \
         "$SLIM_DIR_P/scripts/delivery/channels.cjs" "$SLIM_DIR_P/scripts/delivery/media.cjs" \
         "$SLIM_DIR_P/scripts/delivery/env.cjs" "$SLIM_DIR_P/scripts/delivery/view.cjs" "$SLIM_DIR_P/scripts/delivery/prompt.cjs" \
         "$ROOT/tests/slim-engines.mjs" "$ROOT/tests/html-slim-fixtures.mjs"; do
  if [ -f "$f" ]; then ok; else bad "exists-${f#$ROOT/}" "missing"; fi
done
if cmp -s "$ROOT/LICENSE" "$ENGINES/LICENSE"; then ok
else bad slim-engines-license "plugins/slim/scripts/engines/LICENSE differs from the repo LICENSE"; fi
# the engines' npm manifest is the only package.json the no-npm policy allows
manifests="$(git -C "$ROOT" ls-files -co --exclude-standard plugins scripts tests | grep -E '(^|/)package\.json$')"
if [ "$manifests" = "plugins/slim/scripts/engines/package.json" ]; then ok
else bad one-package-json "expected only plugins/slim/scripts/engines/package.json, got: $(printf '%s' "$manifests" | tr '\n' ' ')"; fi
# slim stands alone: the single-file compressors it was carved from live in fnd only, and nothing in
# the plugin reads an fnd switch or names an fnd tool.
for f in json-slim log-slim figma-node-slim adf-to-md adf-colors env-file; do
  if [ -e "$SLIM_DIR_P/scripts/$f.cjs" ]; then bad "slim-no-copy-$f" "plugins/slim/scripts/$f.cjs is back; the engines replace it"; else ok; fi
done
fndref="$(grep -rnE 'FND_|plugin_fnd_' "$SLIM_DIR_P" 2>/dev/null)"
if [ -z "$fndref" ]; then ok
else bad slim-no-fnd-refs "plugins/slim names an fnd switch or tool: $(printf '%s' "$fndref" | head -3 | sed "s#$ROOT/##" | tr '\n' ' ')"; fi
impure="$(grep -rnE --include='*.cjs' --exclude=media-backend.cjs "\bprocess\.|require\(['\"](node:)?(fs|fs/promises|os|child_process|net|http|https|worker_threads|readline)['\"]\)|\bset(Timeout|Interval|Immediate)\b|\bglobalThis\b" "$ENGINES" 2>/dev/null)"
if [ -z "$impure" ]; then ok
else bad slim-engines-purity "engines/ reaches the host: $(printf '%s' "$impure" | head -3 | sed "s#$ROOT/##" | tr '\n' ' ')"; fi
# the only modules an engine may load are crypto, zlib and its siblings
foreign="$(grep -rnoE --include='*.cjs' --exclude=media-backend.cjs "require\(['\"][^'\"]*['\"]\)" "$ENGINES" 2>/dev/null |
           grep -vE "require\(['\"](node:)?(crypto|zlib)['\"]\)$|require\(['\"]\./([A-Za-z0-9_-]+/)?[A-Za-z0-9_-]+(\.cjs)?['\"]\)$")"
if [ -z "$foreign" ]; then ok
else bad slim-engines-requires "engines/ requires beyond crypto/zlib + siblings: $(printf '%s' "$foreign" | head -3 | sed "s#$ROOT/##" | tr '\n' ' ')"; fi

# Every eval case is a directory the owner's `claude plugin eval plugins/slim` run picks up: its
# case.yaml names itself, and a scaffold it names must exist, be runnable and reach a generator
# that exists. The mocked Jira server answers with the committed fixture, byte for byte.
EVALS="$SLIM_DIR_P/evals"
for c in read-big-json bash-curl-html bash-log mcp-jql lookup-one-fact mcp-a11y-snapshot; do
  y="$EVALS/$c/case.yaml"
  [ -f "$y" ] || { bad "eval-$c" "plugins/slim/evals/$c/case.yaml missing"; continue; }
  if grep -qE '^schema_version: "1\.[0-9]+"$' "$y" && grep -qxF "name: $c" "$y"; then ok
  else bad "eval-$c-head" "case.yaml lacks schema_version \"1.x\" or 'name: $c'"; fi
  if grep -qE '^graders:$' "$y" && grep -qE '^ +type: llm$' "$y"; then ok
  else bad "eval-$c-graders" "case.yaml has no graders list or no llm grader"; fi
  sc="$(sed -n 's/^  scaffold_script: *//p' "$y")"
  [ -n "$sc" ] || continue
  if [ -x "$EVALS/$c/$sc" ]; then ok; else bad "eval-$c-scaffold" "$c/$sc missing or not executable"; fi
  gen="$(grep -oE '_shared/[A-Za-z0-9_-]+\.cjs' "$EVALS/$c/$sc" 2>/dev/null | head -1)"
  if [ -n "$gen" ] && [ -f "$EVALS/$gen" ]; then ok
  else bad "eval-$c-generator" "$c/$sc names no generator under evals/_shared/ that exists ('$gen')"; fi
done
mock_check="$("$NODE_BIN" -e '
  const fs = require("fs"), path = require("path");
  const [dir, fixture] = process.argv.slice(1);
  let listing;
  try { listing = JSON.parse(fs.readFileSync(path.join(dir, "_tools.json"), "utf8")); } catch (e) { console.log("_tools.json: " + e.message); process.exit(0); }
  for (const t of listing.tools || []) {
    const f = path.join(dir, t.name + ".md");
    if (!fs.existsSync(f)) { console.log("no responder for " + t.name); continue; }
    const m = /^---\n([\s\S]*?)\n---\n([\s\S]*)$/.exec(fs.readFileSync(f, "utf8"));
    if (!m || !/^type: fixed$/m.test(m[1])) { console.log(t.name + ".md is not a type: fixed responder"); continue; }
    if (m[2].trim() !== fs.readFileSync(fixture, "utf8").trim()) console.log(t.name + ".md body != " + path.basename(fixture));
  }
' "$EVALS/mocks/atlassian" "$ROOT/tests/fixtures/jql-search-ELC.json" 2>&1)"
if [ -z "$mock_check" ]; then ok; else bad eval-mock-atlassian "$mock_check"; fi
if grep -qxF 'plugins/slim/evals/results/' "$ROOT/.gitignore"; then ok
else bad eval-results-ignored ".gitignore does not ignore plugins/slim/evals/results/ (eval runs write there)"; fi

echo "layout-assertions: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then printf '%s' "$failures"; exit 1; fi
