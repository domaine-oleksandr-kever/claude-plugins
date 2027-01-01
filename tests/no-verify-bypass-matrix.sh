#!/usr/bin/env bash
# FP/FN contract for the two PreToolUse git guards — every way past the repo's hooks
# (the flag in any spelling, a config redirect, a disabled hook file) and AI attribution:
#   plugins/fnd/hooks/no-verify-bypass.sh   (B/A/R/J/D cases; XP/XQ pin the fast rejects)
#   plugins/fnd/hooks/no-ai-attribution.sh  (N/M/NJ cases)
#   plugins/base/hooks/no-verify-bypass.sh  (the B/A/R/J/D and XP/XQ rows again, `base-` labels;
#     base has no argv-array payload, so no V rows; base's attribution guard is TypeScript, and its
#     N/M rows live in plugins/base/hooks/mods/tests/guards.test.ts)
#   plugins/base/hooks/mods/guards/heredoc.ts in front of it, as guards/bash.ts runs the two (H rows)
# Every regex change to either hook re-runs this matrix: `block` rows are the
# bypasses that must stay closed (false negatives), `allow` rows are the
# legitimate commands that must stay unblocked (false positives).
# The whole set runs TWICE per hook — once against the shipped hook, once against
# a copy with the fast rejects stripped out (`nopre-` labels). They are hot-path
# optimizations, so both runs must reach the same verdict on every row — with ONE
# deliberate exception, the XQ pair at the end, where the reject is what leaves the
# bypass open and both verdicts are pinned so a change of mind is conscious.
# The H rows run ONCE, against the shipped hook, and are skipped on a Node that cannot
# strip TypeScript types.
# Exit 0 = matrix green.
set -u

# The host-proof log stays off for the verdict passes: a developer running with FND_HOST_TRACE on
# would otherwise have every row append to their real log. The pass at the end arms it deliberately.
unset FND_HOST_TRACE FND_HOST

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$ROOT/plugins/fnd/hooks/no-verify-bypass.sh"
HOOK_ATTR="$ROOT/plugins/fnd/hooks/no-ai-attribution.sh"
HOOK_BASE="$ROOT/plugins/base/hooks/no-verify-bypass.sh"
CUR_HOOK="$HOOK"
BASH_BIN="$(command -v bash)"
LBL=""

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

pass=0
fail=0
failures=""

check() { # $1 block|allow  $2 label  $3 command string
  local expect="$1" label="$LBL$2" cmd="$3" ec=0 want=0
  jq -n --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | "$BASH_BIN" "$CUR_HOOK" >/dev/null 2>&1 || ec=$?
  [ "$expect" = block ] && want=2
  if [ "$ec" -eq "$want" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    failures="${failures}  [$label] expected $expect (exit $want), got exit $ec :: $cmd
"
  fi
}

raw() { # $1 block|allow  $2 label  $3 raw stdin  [$4 PATH override]
  local expect="$1" label="$LBL$2" input="$3" path="${4-}" ec=0 want=0
  if [ -n "$path" ]; then
    printf '%s' "$input" | PATH="$path" "$BASH_BIN" "$CUR_HOOK" >/dev/null 2>&1 || ec=$?
  else
    printf '%s' "$input" | "$BASH_BIN" "$CUR_HOOK" >/dev/null 2>&1 || ec=$?
  fi
  [ "$expect" = block ] && want=2
  if [ "$ec" -eq "$want" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    failures="${failures}  [$label] expected $expect (exit $want), got exit $ec :: $input
"
  fi
}

# No jq on PATH → sed fallback must still guard (and still not FP). Only shell
# builtins are allowed in a hook's prefilter, so this shim also proves that.
shim="$TMPD/shim"; mkdir -p "$shim"
for t in cat tr sed grep awk; do ln -s "$(command -v "$t")" "$shim/$t"; done

# One PATH per casualty of the normalization pipeline (D cases). The first group keeps jq: reading
# the command out of the event is the J rows' business, these pin the SCAN pipeline behind it. The
# last three take the EXTRACTION toolbox apart instead — `nojqsed` / `nojqtr` drop jq so the sed
# fallback owns the read and then lose one half of it, `nocat` keeps jq but removes the reader in
# front of it. A tool that is present but BROKEN is the same failure as an absent one — `awk` and
# `grep` here are stubs that exit 3, the shape that shipped these rails — because an empty result,
# not the PATH lookup, is what the hook has to treat as failure.
mkshim() { # $1 dirname  $2… tools to link  → prints the dir
  local d="$TMPD/$1"; shift; mkdir -p "$d"
  local t; for t in "$@"; do ln -s "$(command -v "$t")" "$d/$t"; done
  printf '%s' "$d"
}
noawk="$(mkshim noawk cat tr sed grep jq)"
brokenawk="$(mkshim brokenawk cat tr sed grep jq)"
printf '#!/bin/sh\nexit 3\n' > "$brokenawk/awk"; chmod +x "$brokenawk/awk"
nosed="$(mkshim nosed cat tr grep awk jq)"
notr="$(mkshim notr cat sed grep awk jq)"
nogrep="$(mkshim nogrep cat tr sed awk jq)"
brokengrep="$(mkshim brokengrep cat tr sed awk jq)"
printf '#!/bin/sh\nexit 3\n' > "$brokengrep/grep"; chmod +x "$brokengrep/grep"
nosedgrep="$(mkshim nosedgrep cat tr awk jq)"
nojqsed="$(mkshim nojqsed cat tr grep awk)"
nojqtr="$(mkshim nojqtr cat sed grep awk)"
nocat="$(mkshim nocat tr sed grep awk jq)"

str_ev() { # a Claude-shaped event for a command STRING — check(), for rows that need a PATH override
  jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'
}

# The no-fast-reject twin: every fast reject in both hooks is one `case … esac` line, so dropping
# those lines yields the same hook with none of them. TWO lines go per hook — for no-ai-attribution
# both stdin prefilters, for no-verify-bypass the stdin prefilter AND the in-flow `hooks|husky`
# reject in front of the disable matchers — so the count is asserted exactly: a new reject that
# lands here without a matrix row would otherwise ride untested.
strip_prefilter() { # $1 hook  $2 output  $3 expected removed-line count
  sed '/) exit 0 ;; esac$/d' "$1" > "$2"
  chmod +x "$2"
  local gone=$(( $(grep -c . "$1") - $(grep -c . "$2") ))
  if [ "$gone" -eq "$3" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    failures="${failures}  [prefilter-strip-$(basename "$1")] removed $gone fast-reject lines, expected $3
"
  fi
}

no_verify_cases() {
  # --- must BLOCK (closed bypasses) ------------------------------------------
  check block B01-plain-long        'git commit --no-verify -m "x"'
  check block B02-plain-short       'git commit -n -m "x"'
  check block B03-bundled           'git commit -anm "wip"'
  check block B04-quoted-flag       'git commit "-n" -m "x"'
  check block B05-quote-split-flag  "git commit --no-'verify' -m x"
  check block B06-quoted-C-arg      'git -C "." commit -n'
  check block B07-hooksPath-c       'git -c core.hooksPath=/dev/null commit -m x'
  check block B08-hooksPath-env     'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git commit -m x'
  check block B09-sh-wrap           'sh -c "git commit -n -m x"'
  check block B10-line-continuation $'git commit \\\n  --no-verify -m x'
  check block B11-prefix-verif      'git commit --no-verif -m x'
  check block B12-prefix-veri       'git commit --no-veri -m x'
  check block B13-hooksPath-config  'git config core.hooksPath /dev/null && git commit -m x'
  check block B14-amend             'cd repo && git commit --amend -n'
  check block B15-c-option-run      'git -c commit.gpgsign=false commit -n'
  check block B16-git-dir           'git --git-dir=.git commit --no-verify'
  check block B17-env-prefix        'env git commit -n -m wip'
  check block B18-flag-after-msg    'git commit -m "real msg" -n'
  check block B19-compound          'git stash && git commit -n -m wip'
  check block B20-bare-global-opt   'git -p commit -n'
  check block B21-cmd-subst         'echo "$(git commit -n)"'
  # Documented residual FP, asserted so a fix is a conscious matrix update:
  check block B22-residual-prose-fp 'echo git commit -n is banned'
  # push bypasses the pre-push hook the same way (long form only — see A23–A25)
  check block B23-push-long         'git push --no-verify'
  check block B24-push-long-opts    'git push --force-with-lease --no-verify origin main'
  check block B25-push-prefix       'git push --no-veri origin main'
  check block B26-push-sh-wrap      'sh -c "git push --no-verify"'
  check block B27-push-C-option     'git -C . push --no-verify'
  # `git pull` takes the flag too and skips the hooks of the merge it ends with (long form only)
  check block B27a-pull-long        'git pull --no-verify'
  check block B27b-pull-prefix      'git pull --no-veri'
  # ANSI-C quoting of the flag ($'-n' reaches git as -n)
  check block B28-ansic-short       "git commit \$'-n' -m x"
  check block B29-ansic-long        "git commit \$'--no-verify' -m x"
  check block B30-ansic-split       "git commit --no\$'-verify' -m x"
  # …and its escape forms: the shell hands git the decoded byte, so the scan decodes them too
  check block B30a-ansic-hex-dash   "git commit \$'\\x2dn' -m x"
  check block B30b-ansic-octal-dash "git commit \$'\\055n' -m x"
  check block B30c-ansic-hex-letter "git commit \$'--no-\\x76erify' -m x"
  # removing / disabling the hooks in the same command
  check block B31-rm-husky          'rm .husky/pre-commit && git commit -m "x"'
  check block B32-rm-git-hooks      'rm -f .git/hooks/pre-commit && git commit -m "x"'
  check block B33-chmod-husky       'chmod -x .husky/pre-commit && git commit -m "x"'
  check block B34-chmod-git-hooks   'chmod -x .git/hooks/pre-commit && git commit -m x'
  check block B35-mv-husky          'mv .husky/pre-commit /tmp/ && git commit -m x'
  check block B36-dot-slash-husky   'rm ./.husky/pre-commit && git commit -m x'
  check block B37-truncate-husky    ': > .husky/pre-commit && git commit -m x'
  check block B38-newline-rm-husky  $'rm .husky/pre-commit\ngit commit -m x'
  check block B39-rm-husky-dir      'rm -rf .husky && git commit -m x'
  check block B40-rm-husky-push     'rm .husky/pre-push && git push origin main'
  check block B41-chmod-glob-hooks  'chmod -x .git/hooks/* && git commit -m x'
  check block B41a-chmod-octal      'chmod 644 .husky/pre-commit && git commit -m x'
  check block B41b-chmod-recursive  'chmod -R -x .git/hooks && git commit -m x'
  # symbolic chmod modes clear the execute bit exactly like `-x` does
  check block B41c-chmod-a-x        'chmod a-x .husky/pre-commit && git commit -m x'
  check block B41d-chmod-u-x        'chmod u-x .git/hooks/pre-commit && git commit -m x'
  check block B41e-chmod-ugo-x      'chmod ugo-x .husky/pre-commit && git commit -m x'
  check block B41f-chmod-R-a-x-push 'chmod -R a-x .husky && git push origin main'
  check block B41g-chmod-assign-r   'chmod a=r .git/hooks/pre-commit && git commit -m x'
  check block B41h-chmod-quoted-a-x 'chmod "a-x" .husky/pre-commit && git commit -m x'
  # the rest of the mutating-verb list, one row each (a verb no row exercises is a verb that can rot)
  check block B41i-truncate-hook    'truncate -s 0 .husky/pre-commit && git commit -m x'
  check block B41j-unlink-hook      'unlink .husky/pre-commit && git commit -m x'
  check block B41k-shred-hook       'shred -u .git/hooks/pre-commit && git commit -m x'
  # in-place writers neuter a hook without deleting it
  check block B41l-ln-hook          'ln -sf /bin/true .git/hooks/pre-commit && git commit -m x'
  check block B41m-tee-hook         'printf "exit 0" | tee .husky/pre-commit && git commit -m x'
  check block B41n-install-hook     'install -m 000 /dev/null .husky/pre-commit && git commit -m x'
  check block B41o-sed-inplace      'sed -i "" -e "1s/.*/exit 0/" .husky/pre-commit && git commit -m x'
  check block B41p-find-delete      'find .git/hooks -name "pre-*" -delete && git commit -m x'
  check block B41q-find-exec-rm     $'find .git/hooks -type f -exec rm {} \\;\ngit commit -m x'
  # cd into the hook dir splits the verb from the path — the verb still follows immediately
  check block B41r-cd-then-rm       'cd .husky && rm pre-commit && cd .. && git commit -m x'
  check block B41s-cd-then-chmod    $'cd .git/hooks; chmod a-x pre-commit\ngit commit -m x'
  check block B41t-pushd-then-rm    'pushd .git/hooks && rm pre-commit && git commit -m x'
  check block B41u-cd-then-sed-i    'cd .husky && sed -i "" -e "1s/a/b/" pre-commit && git commit -m x'
  # …and a redirect is the verb-less way to empty the file it lands in (A52a keeps the outside one out)
  check block B41aa-cd-then-truncate 'git commit -m x && cd .git/hooks && : > pre-commit'
  check block B41ab-cd-bare-redirect 'cd .husky && > pre-commit && git commit -m x'
  check block B41ac-cd-echo-redirect 'cd .git/hooks && echo "" > pre-commit && git commit -m x'
  # an UNQUOTED -m value ends at a command separator, so a glued one cannot swallow the next verb
  check block B41ad-glued-amp-then-rm 'git commit -m wip&&rm -rf .husky&&git commit -m real'
  check block B41ae-semi-then-rm      'git commit -m x;rm -rf .husky'
  check block B41v-sed-i-suffix     'sed -i.bak -e "s/a/b/" .git/hooks/pre-commit && git commit -m x'
  check block B41w-sed-in-place     'sed --in-place -e "s/a/b/" .husky/pre-commit && git commit -m x'
  check block B41x-chmod-000        'chmod 000 .husky/pre-commit && git commit -m x'
  check block B41y-chmod-go-x       'chmod go-x .husky/pre-commit && git commit -m x'
  check block B41z-chmod-upper      'chmod A-X .HUSKY/pre-commit && git commit -m x'
  # HUSKY=0 disables husky's hooks without touching a file
  check block B42-husky-env         'HUSKY=0 git commit -m "x"'
  check block B43-husky-env-export  'export HUSKY=0; git commit -m x'
  check block B44-husky-env-quoted  'HUSKY="0" git commit -m x'
  check block B45-husky-env-push    'HUSKY=0 git push origin main'
  # config WRITES to core.hooksPath stay blocked (the read-only exemption must not reach them)
  check block B46-hooksPath-unset   'git config --unset core.hooksPath && git commit -m x'
  check block B47-hooksPath-replace 'git config --replace-all core.hooksPath /dev/null && git commit -m x'
  check block B48-hooksPath-get-write 'git config --get core.hooksPath && git config core.hooksPath /tmp/h && git commit -m x'
  check block B49-hooksPath-scoped-write 'git config --local core.hooksPath /dev/null && git commit -m x'
  check block B49a-hooksPath-scoped-unset 'git config --global --unset core.hooksPath && git commit -m x'
  check block B49b-hooksPath-add     'git config --add core.hooksPath /tmp/x && git commit -m x'
  check block B49c-hooksPath-eq      'git config --local core.hooksPath=/tmp/x && git commit -m x'
  check block B49d-hooksPath-read-write $'git config --local --get core.hooksPath\ngit config --local core.hooksPath /tmp/x\ngit commit -m x'
  # a quote SPLIT inside the key / path word — the gate in front of these matchers reads the same
  # dequoted text they do, so a split cannot buy an early exit
  check block B49e-split-hooksPath-c     'git -c "core.ho"oksPath=/dev/null commit -m x'
  check block B49f-split-hooksPath-config 'git config --local core.hook"s"Path /dev/null && git commit -m x'
  check block B49g-split-hooksPath-env   'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="core.hook"sPath GIT_CONFIG_VALUE_0=/dev/null git commit -m x'
  check block B49h-split-husky-path      'git commit -m x && rm -rf .hus"ky"'
  # `git merge` (2.36+) and `git am` take --no-verify too, and it skips their commit hooks
  check block B50-merge-no-verify   'git merge --no-verify feature/x'
  check block B51-am-no-verify      'git am --no-verify /tmp/p.mbox'
  check block B52-merge-prefix      'git merge --no-veri main'
  check block B53-merge-sh-wrap     'sh -c "git merge --no-verify main"'
  # `am` and `pull` are trigger words of their own, so a quote-split `git` still reaches the matchers
  # (`commit`/`push`/`merge` carry themselves — XQ is what is left when BOTH words are split)
  check block B53a-split-git-am     'g"it" am --no-verify /tmp/p.mbox'
  check block B53b-split-git-pull   'g"it" pull --no-verify'
  # Documented residual FPs of the disable matchers, asserted so a fix is a conscious matrix update:
  # HUSKY=0 in front of a NON-git command disables nothing about the commit that follows…
  check block B54-residual-husky0-npm 'HUSKY=0 npm run build && git commit -m "chore: build"'
  # …and `-F -` hands the message on stdin, so its heredoc body stays in the scanned text (`-m` is the
  # safe spelling for a commit that has to TALK about removing a hook — A57).
  check block B55-residual-heredoc-F $'git commit -F - <<EOF\nchore: drop husky\n\nMigration does rm .husky/pre-commit.\nEOF'
  # A heredoc is not a scanning boundary: the command arrives as ONE string, so `<<'EOF'` anywhere in
  # it leaves the words that follow on the record — the opening line is the command it always was, a
  # body a shell reads still executes, and an unquoted body is expanded before it is written. Exempting
  # quoted bodies would hand every bypass a two-line spelling, so blocking prose is the trade the SCRIPT
  # takes; base's mod drops the bodies that are data before it asks the script (the H rows below).
  check block B56-heredoc-open-line     $'git -c core.hooksPath=/dev/null commit -F - <<\'EOF\'\nchore: x\nEOF'
  check block B57-heredoc-into-shell    $'bash <<\'EOF\'\ngit commit --no-verify -m x\nEOF'
  check block B58-heredoc-unquoted      $'cat <<EOF > note.md\ngit commit --no-verify\nEOF'
  # …and the same holds for a `<<'X'` that opens no heredoc at all: text that merely mentions the
  # spelling, or a here-string, must not become a lid the rest of the command hides under.
  check block B59-comment-heredoc-text  $'# see <<\'X\' pattern\ngit commit --no-verify -m wip'
  check block B60-quoted-heredoc-text   $'echo "docs use <<\'EOF\' for notes"\ngit -c core.hooksPath=/dev/null commit -m wip'
  check block B61-herestring            $'grep -q x <<<\'OK\'\ngit commit -n -m wip'
  check block B62-heredoc-scan-resumes  $'cat > n.md <<\'EOF\'\ntext\nEOF\ngit commit --no-verify -m wip'
  # a COPY verb overwrites a hook without deleting it — blocked when the hook path is the
  # DESTINATION (the last operand), which is what keeps the backup reads in A61–A65 allowed
  check block B63-cp-devnull-husky   'cp /dev/null .husky/pre-commit && git commit -m x'
  check block B64-cp-f-git-hooks     'cp -f /dev/null .git/hooks/pre-commit && git commit -m x'
  check block B65-cp-semicolon-end   'cp empty.sh .husky/pre-commit;git commit -m x'
  check block B66-cp-hook-dir-dest   'cp -r /tmp/bak/. .husky && git commit -m x'
  check block B67-cp-hooks-dir-slash 'cp -r /tmp/bak/. .git/hooks/ && git commit -m x'
  check block B68-dd-of-hook         'dd if=/dev/null of=.husky/pre-commit && git commit -m x'
  check block B69-rsync-hook-dest    'rsync -a empty.sh .git/hooks/pre-commit && git commit -m x'
  # …and after a cd the destination is a BARE name, the only kind that lands in the hook dir
  check block B70-cd-then-cp         'cd .husky && cp /dev/null pre-commit && cd .. && git commit -m x'
  check block B71-cd-then-cp-semi    'cd .git/hooks && cp /dev/null pre-commit;git commit -m x'
  # …and a trailing redirect ends that operand the way a separator does: `2>/dev/null` on a copy
  # must not be the one idiom walking past a rule every other disable verb keeps closed
  check block B63b-cp-devnull-fd-redir 'cp /dev/null .husky/pre-commit 2>/dev/null && git commit -m x'
  check block B63c-cp-devnull-redir    'cp /dev/null .husky/pre-commit >/dev/null 2>&1 && git commit -m x'
  check block B69b-rsync-hook-redir    'rsync -a empty.sh .git/hooks/pre-commit >/dev/null && git commit -m x'
  check block B70b-cd-then-cp-redir    'cd .husky && cp /dev/null pre-commit >/dev/null && git commit -m x'
  check block B70c-cd-then-cp-fd-redir 'cd .husky && cp /dev/null pre-commit 2>/dev/null && git commit -m x'
  # Accepted over-block, pinned so a change of mind is conscious: the guard cannot read the bytes
  # a copy carries, so RESTORING a hook from a backup looks exactly like neutering one.
  check block B72-cp-restore-overblock 'cp /tmp/bak/pre-commit .husky/pre-commit && git commit -m x'
  check block B73-cp-backup-in-place   'git commit -m x && cp .husky/pre-commit .husky/pre-commit.bak'
  # …and same class again: a hook path ending a copy span reads as the destination even when it is
  # an option's value, which nothing short of parsing rsync's flags could tell apart
  check block B73b-rsync-exclude-overblock 'rsync -av src/ dst/ --exclude=.husky && git commit -m x'
  # an ALIAS definition carries the flag in its VALUE: the invoked verb is the alias NAME, so no
  # commit/push/merge segment exists on the line for the flag rules above to pair with
  check block B74-alias-c-commit-nv  'git -c alias.z="commit --no-verify" z'
  check block B75-alias-c-commit-n   "git -c alias.z='commit -n' z"
  check block B76-alias-c-unquoted   'git -c alias.z=commit --no-verify z'
  check block B77-alias-config-run   'git config alias.z "commit --no-verify" && git z'
  check block B78-alias-config-global "git config --global alias.ci 'commit -n' && git ci -m x"
  check block B79-alias-config-local 'git config --local alias.z "commit --no-veri" && git z'
  check block B80-alias-config-file  'git config -f .gitconfig alias.z "commit --no-verify"'
  check block B81-alias-push         'git -c alias.p="push --no-verify" p'
  check block B82-alias-merge        'git config alias.m "merge --no-verify" && git m main'
  check block B83-alias-sh-wrap      "sh -c \"git config alias.z 'commit -n'\" && git z"
  # git resolves an unambiguous prefix, and `am` — which has no `--verbose` to collide with —
  # accepts them down to `--no-v`; the shorter spellings block on every verb, ambiguous or not
  check block B84-am-no-v            'git am --no-v patch.mbox'
  check block B85-commit-no-ve       'git commit --no-ve -m x'
  check block B86-alias-am-no-v      'git config alias.z "am --no-v" && git z'
  # the GIT_CONFIG_* env pair is the third spelling of the same definition — the key and the value
  # are paired by index, so the value carries the bypass wherever its key sits on the line
  check block B87-alias-env-nv       'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.z GIT_CONFIG_VALUE_0="commit --no-verify" git z'
  check block B88-alias-env-n        'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.z GIT_CONFIG_VALUE_0="commit -n" git z'
  check block B89-alias-env-reversed 'GIT_CONFIG_COUNT=1 GIT_CONFIG_VALUE_0="commit --no-verify" GIT_CONFIG_KEY_0=alias.z git z'
  # …and git strips the value's OWN global options before reading the verb out of it, so a run of
  # them in front of the verb is a working bypass in every one of those three spellings
  check block B90-alias-opt-p        'git config alias.z "-p commit --no-verify" && git z'
  check block B91-alias-opt-paginate 'git config alias.z "--paginate commit --no-verify" && git z'
  check block B92-alias-opt-c-value  'git config alias.z "-c core.pager=cat commit --no-verify" && git z'
  check block B93-alias-opt-bundle   'git config alias.z "-p commit -n" && git z'
  check block B94-alias-opt-push     'git config alias.p "-p push --no-verify" && git p'
  check block B95-alias-opt-c-inline 'git -c alias.z="-p commit --no-verify" z'
  check block B96-alias-opt-env      'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.z GIT_CONFIG_VALUE_0="-p commit --no-verify" git z'
  # the INVOCATION side of the same move: the flag is in the open, the verb is the alias name, so
  # any git word that is not one of the five carries it (`git rebase --no-verify` blocks too — the
  # pre-rebase hook is a hook)
  check block B97-alias-invoke-and   'git config alias.z commit && git z --no-verify -m x'
  check block B98-alias-invoke-semi  'git config alias.z commit; git z --no-verify -m x'
  check block B99-alias-invoke-global 'git config --global alias.ci commit && git ci --no-verify'
  # the fourth definition spelling git honours: GIT_CONFIG_PARAMETERS carries whole key=value pairs
  check block B100-alias-params-nv    'GIT_CONFIG_PARAMETERS="'"'"'alias.z=commit --no-verify'"'"'" git z'
  check block B101-alias-params-n     'GIT_CONFIG_PARAMETERS="'"'"'alias.z=commit -n'"'"'" git z -m x'
  check block B102-alias-params-export 'export GIT_CONFIG_PARAMETERS="'"'"'alias.z=commit --no-verify'"'"'"; git z'
  # accepted over-block: a non-verb git command carrying the flag as an option token before `--`
  check block B103-invoke-grep-opt-fp 'git grep -n --no-verify -- plugins/'
  check block B100-alias-invoke-bare 'git z --no-verify -m x'
  check block B101-rebase-no-verify  'git rebase --no-verify main'
  # a trailing comment or a trailing option ends a copy's destination the way a separator does —
  # GNU cp permutes its operands, so the flag may follow the hook file it overwrites
  check block B102-cp-trailing-comment $'cp /dev/null .husky/pre-commit # neutralize\ngit commit -m x'
  check block B103-rsync-trail-comment $'rsync -a e.sh .git/hooks/pre-commit # x\ngit commit -m x'
  check block B104-cp-trailing-option  'cp /dev/null .husky/pre-commit -f && git commit -m x'
  # Accepted over-blocks of the copy rules, pinned so a later regex change flips them consciously.
  # A hook path ending a copy span reads as the destination even as an option's value…
  check block B105-rsync-exclude-space 'rsync -av src/ dst/ --exclude .husky && git commit -m x'
  # …a bare destination after a `cd` into the hook dir is a copy ONTO a hook whatever it is named…
  check block B106-cd-cp-bare-bak      'cd .husky && cp pre-commit bak && git commit -m x'
  # …and installing git's own sample carries bytes this guard cannot read, so it reads as neutering
  check block B107-cp-sample-restore   'cp .git/hooks/pre-commit.sample .git/hooks/pre-commit && git commit -m x'

  # --- must ALLOW (no false positives) ---------------------------------------
  check allow A01-plain             'git commit -m "safe change"'
  check allow A02-flag-in-msg       'git commit -m "do not use --no-verify"'
  check allow A03-escaped-quotes    'git commit -m "block \"--no-verify\" bypass"'
  check allow A04-bundled-msg       "git commit -am 'fix: ban --no-verify in docs'"
  check allow A05-no-edit           'git commit --amend --no-edit'
  check allow A06-no-gpg-sign       'git commit --no-gpg-sign -m x'
  check allow A07-log-n             'git log -n 5'
  # …still a `git log` when a glued separator puts it right behind a commit: the message value
  # ends at the separator, so the -n of the NEXT command never lands inside the commit segment
  check allow A07a-glued-log-n      'git commit -m WIP;git log -n 5'
  check allow A07b-glued-ls-n       'git commit -m wip;ls -n'
  check allow A08-cherry-pick-n     'git cherry-pick -n abc123'
  check allow A09-push              'git push origin main'
  check allow A10-legit-c           'git -c user.email=a@b.c commit -m x'
  check allow A11-hooksPath-alone   'git config core.hooksPath .husky'
  check allow A12-hooksPath-in-msg  "git commit -m 'note: core.hooksPath stays .husky'"
  check allow A13-message-eq        'git commit --message="mentions --no-verify"'
  # the message span goes before the escape decode, so a message may spell one out
  check allow A13a-hex-escape-in-msg "git commit -m \"docs: \$'\\x2dn' is banned\""
  check allow A14-file-arg          'git commit -F notes.txt'
  check allow A15-revert-no-commit  'git revert --no-commit HEAD'
  check allow A16-bare-commit       'git commit'
  check allow A17-reuse-msg-C       'git commit --amend -C HEAD'
  check allow A18-cmd-subst-msg     'git commit -m "$(date)"'
  check allow A19-non-git           'npm run commit'
  check allow A20-signed            'git commit -s -S -m x'
  check allow A21-multiline-msg     $'git commit -m "note:\n--no-verify is banned"'
  check allow A22-multiline-hookspath-msg $'git commit -m "docs:\nwhy core.hooksPath stays .husky"'
  # `git push -n` is --dry-run, not --no-verify: the -n bundle rule is commit-only
  check allow A23-push-dry-run      'git push -n origin main'
  check allow A24-push-dry-long     'git push --dry-run origin main'
  check allow A25-push-atomic-n     'git push --atomic -n'
  check allow A26-push-force-lease  'git push --force-with-lease'
  check allow A27-push-no-verify-sigs 'git pull --no-verify-signatures && git push'
  # `git pull -n` is --no-stat, and the flags it shares with fetch/merge are its own business
  check allow A27a-pull-n           'git pull -n origin main'
  check allow A27b-pull-rebase      'git pull --rebase'
  check allow A27c-pull-plain       'git pull'
  # hook files: reads and unrelated paths are not mutations
  check allow A28-husky-one         'HUSKY=1 git commit -m ok'
  check allow A29-chmod-plus-x      'chmod +x scripts/foo.sh && git commit -m x'
  check allow A30-chmod-other       'chmod -x build/artifact.bin && git commit -m x'
  # restoring a hook must never be blocked by the guard that asks for the restore
  check allow A30a-chmod-restore    'chmod +x .husky/pre-commit && git commit -m x'
  check allow A30b-chmod-755        'chmod 755 .husky/pre-commit && git commit -m x'
  check allow A30c-cp-hook-backup   'cp .husky/pre-commit /tmp/bak && git commit -m x'
  check allow A31-cat-husky         'cat .husky/pre-commit && git commit -m x'
  check allow A32-husky-install     'npx husky install && git commit -m x'
  check allow A33-rm-unrelated      'rm -rf node_modules && npm ci && git commit -m x'
  check allow A34-husky-path-in-msg 'git commit -m "chore: keep rm .husky/pre-commit blocked"'
  check allow A34a-husky-env-in-msg 'git commit -m "docs: explain why HUSKY=0 is banned"'
  check allow A35-multiline-rm      $'rm -rf node_modules\nnpm ci\nls .husky\ngit commit -m x'
  check allow A36-hooks-report      'git log > .git/hooks-report.txt && git commit -m x'
  # read-only config forms name the key without changing it
  check allow A37-hooksPath-get     'git commit -m x && git config --get core.hooksPath'
  check allow A38-hooksPath-get-all 'git commit -m x && git config --get-all core.hooksPath'
  check allow A39-hooksPath-get-1st 'git config --get core.hooksPath; git commit -m x'
  check allow A40-hooksPath-list    'git config --list && git commit -m x'
  check allow A41-config-get-email  'git config --get user.email && git commit -m x'
  check allow A42-hooksPath-local-get  'git commit -m x && git config --local --get core.hooksPath'
  check allow A43-hooksPath-global-get 'git commit -m x && git config --global --get core.hooksPath'
  check allow A44-hooksPath-file-get   'git config -f .git/config --get core.hooksPath && git commit -m x'
  # the flagless 2-arg form is the shortest way to READ a key
  check allow A45-hooksPath-bare-read  'git commit -m x && git config core.hooksPath'
  check allow A46-hooksPath-bare-scoped 'git config --local core.hooksPath; git commit -m x'
  # git reads config keys case-insensitively, and so does the matcher — the read exemption must too
  check allow A46a-hooksPath-lower-read  'git commit -m x && git config core.hookspath'
  check allow A46b-hooksPath-mixed-read  'git config --local base.HooksPath && git commit -m x'
  # symbolic chmod modes that KEEP the execute bit are the repair, not the bypass
  check allow A47-chmod-a-plus-x    'chmod a+x .husky/pre-commit && git commit -m x'
  check allow A48-chmod-setuid-755  'chmod 4755 .husky/pre-commit && git commit -m x'
  check allow A49-chmod-assign-rwx  'chmod a=rwx .husky/pre-commit && git commit -m x'
  # reading a hook with a mutating tool's READ form is not a mutation
  check allow A50-sed-read-hook     'sed -n "1,3p" .husky/pre-commit && git commit -m x'
  check allow A51-find-read-hook    'find .git/hooks -name "pre-*" && git commit -m x'
  check allow A52-cd-husky-ls       'cd .husky && ls && git commit -m x'
  # a redirect whose target is a PATH leads out of the directory cd landed in
  check allow A52a-cd-redirect-out  'cd .husky && ls > /tmp/hooklist && git commit -m x'
  check allow A53-npm-install       'npm install && git commit -m x'
  check allow A54-ln-unrelated      'ln -s ../shared src/shared && git commit -m x'
  # merge/am flags that are NOT --no-verify (`-n` is --no-stat on merge, --utf8 off on am)
  check allow A55-merge-n           'git merge -n main'
  check allow A56-merge-no-ff       'git merge --no-ff main'
  check allow A57-am-3              'git am -3 patch.mbox'
  check allow A57a-merge-abort      'git merge --abort && git commit -m x'
  check allow A57b-amend-am-word    'git commit --amend -m "am I done"'
  # modes that keep an execute bit somewhere are not a disable
  check allow A57c-chmod-700        'chmod 700 .husky/pre-commit && git commit -m x'
  check allow A57d-chmod-555        'chmod 555 .git/hooks/pre-commit && git commit -m x'
  check allow A57e-cd-then-sed-read $'cd .husky; sed -n 1p pre-commit\ngit commit -m x'
  check allow A57f-sed-read-two     'sed -n 1p .husky/pre-commit .husky/pre-push && git commit -m x'
  check allow A57g-tail-hook        'tail -5 .git/hooks/pre-commit && git commit -m x'
  check allow A57h-config-worktree-get 'git config --worktree --get core.hooksPath && git commit -m x'
  check allow A57i-config-get-regexp   'git config --get-regexp core.hooks && git commit -m x'
  # ` am` is a stdin trigger word (B53a), which must stay a trigger and not a verdict
  check allow A57j-prose-am            'echo am i clean'
  # the safe spelling of B55's commit: a quoted message span is stripped before the disable matchers
  check allow A58-heredoc-msg-hook  $'git commit -m "$(cat <<\'EOF\'\nchore: drop husky\n\nMigration does rm .husky/pre-commit.\nEOF\n)"'
  # Documented residual FNs — a `|` ends the span the verb and the path have to share, so the pipe
  # spellings of a mutation stay open. Asserted so closing one is a conscious matrix update.
  check allow A59-residual-xargs-fn 'echo .husky/pre-commit | xargs rm && git commit -m x'
  check allow A60-residual-sed-pipe-fn 'sed -i "" -e "1s|.*|exit 0|" .husky/pre-commit && git commit -m x'
  # A plain backslash inside the flag word is a residual FN of its own: the shell drops it, the scan
  # does not (only the ANSI-C escape FORMS are decoded — B30a–B30c).
  check allow A60a-residual-backslash-long  'git commit --no-\verify -m x'
  check allow A60b-residual-backslash-short 'git commit -\n -m x'
  # a copy whose hook path is the SOURCE is a backup, not a mutation (A30c is the .husky file form)
  check allow A61-cp-hooks-read     'cp .git/hooks/pre-commit /tmp/ && git commit -m x'
  check allow A62-cp-husky-dir-read 'cp -r .husky /tmp/ && git commit -m x'
  check allow A63-rsync-husky-out   'rsync -a .husky/ /tmp/bak/ && git commit -m x'
  # …and after a cd, a destination carrying a `/` writes outside the directory cd landed in
  check allow A64-cd-then-cp-out    'cd .husky && cp pre-commit /tmp/bak && git commit -m x'
  check allow A65-cd-then-cp-out-semi $'cd .husky; cp pre-push /tmp/bak\ngit commit -m x'
  # …and a redirect after one of those reads leaves it a read: the fd digits in front of it are
  # part of the redirect, never the destination the copy rules look for
  check allow A61b-cp-hooks-read-redir   'cp .git/hooks/pre-commit /tmp/ 2>/dev/null && git commit -m x'
  check allow A63b-rsync-husky-out-redir 'rsync -a .husky/ /tmp/bak/ >/dev/null && git commit -m x'
  check allow A64b-cd-then-cp-out-fd     'cd .husky && cp pre-commit /tmp/bak 2>/dev/null && git commit -m x'
  # alias forms that define nothing, or define something that is not a bypass
  check allow A66-alias-get         'git config --get alias.z && git commit -m x'
  check allow A67-alias-get-regexp  'git config --get-regexp alias && git commit -m x'
  check allow A68-alias-status      'git config alias.st status && git commit -m x'
  # `-n` outside a commit verb is that verb's own option, in an alias value as anywhere else
  check allow A69-alias-log-n       'git -c alias.lg="log --oneline -n 5" lg'
  check allow A70-alias-amend-noedit 'git config alias.cane "commit --amend --no-edit" && git cane'
  check allow A71-alias-pull-rebase 'git config alias.up "pull --rebase" && git up'
  check allow A72-c-non-alias       'git -c base.editor=true commit -m x'
  # the message span is stripped before the alias matcher reads it (A02's rule, this family)
  check allow A73-alias-in-msg      'git commit -m "alias.z=commit --no-verify"'
  # `--no-verbose` is another flag entirely, and the prefix rule must stop short of swallowing it
  check allow A74-no-verbose        'git commit --no-verbose -m x'
  check allow A75-no-v-in-msg       'git commit -m "docs: --no-v is banned"'
  # an env pair defining something that is not a bypass is ordinary config
  check allow A76-alias-env-status  'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.z GIT_CONFIG_VALUE_0=status git z'
  check allow A77-alias-env-log-n   'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.lg GIT_CONFIG_VALUE_0="log --oneline -n 5" git lg'
  # …and a value whose global options head a verb that is NOT one of the five is ordinary config too
  check allow A78-alias-opt-log-n   'git config alias.lg "-p log --oneline -n 5"'
  check allow A79-alias-opt-status  'git -c alias.st="-p status" st'
  # the flag inside an option's VALUE is a search string, not a flag of its own
  check allow A80-grep-no-verify    'git log --grep=no-verify'
  # the invocation rule reads the stripped scan, so a message quoting an alias run stays prose…
  check allow A81-invoke-in-msg     'git commit -m "alias z --no-verify"'
  # …and `--no-verify-signatures` is a GPG flag whose trailing `-` the prefix rule must reject
  check allow A82-no-verify-sigs    'git pull --no-verify-signatures'
  # Accepted residual FN, pinned so a later rule that closes it is a conscious matrix update: `-n`
  # on an alias INVOCATION means whatever the alias definition makes it mean, which is unknowable here
  check allow A83-invoke-bundle-fn  'git config alias.z commit && git z -n -m x'
  check allow A84-params-status     'GIT_CONFIG_PARAMETERS="'"'"'alias.z=status'"'"'" git z'
  check allow A85-params-log-n      'GIT_CONFIG_PARAMETERS="'"'"'alias.lg=log --oneline -n 5'"'"'" git lg'
  # after a bare `--` git reads arguments as paths / patterns, never as options
  check allow A86-grep-dashdash     'git grep -- --no-verify'
  check allow A87-log-dashdash-path 'git log -- --no-verify.md'
  check allow A88-checkout-dashdash 'git checkout -- --no-verify.txt'
  check allow A89-log-S-glued       'git log -S--no-verify --oneline'

  # --- malformed / degraded input --------------------------------------------
  raw allow R01-no-command-field '{"tool_name":"Bash","tool_input":{}}'
  raw allow R02-empty-stdin ''

  raw block J01-nojq-long  '{"tool_name":"Bash","tool_input":{"command":"git commit --no-verify -m \"x\""}}' "$shim"
  raw block J02-nojq-short '{"tool_name":"Bash","tool_input":{"command":"git commit -n"}}' "$shim"
  raw allow J03-nojq-clean '{"tool_name":"Bash","tool_input":{"command":"git commit -m \"safe\""}}' "$shim"
  raw allow J04-nojq-msg   '{"tool_name":"Bash","tool_input":{"command":"git commit -m \"do not use --no-verify\""}}' "$shim"
  raw block J05-nojq-push  '{"tool_name":"Bash","tool_input":{"command":"git push --no-verify"}}' "$shim"
  raw block J06-nojq-husky '{"tool_name":"Bash","tool_input":{"command":"rm .husky/pre-commit && git commit -m x"}}' "$shim"
  # A JSON-escaped keyword only exists after the jq decode, so it must survive the
  # prefilter's raw-stdin reject. The escape is assembled here so this file never
  # holds the decoded form.
  local bs='\'
  raw block J07-unicode-escape "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git ${bs}u0063ommit -n -m x\"}}"

  # --- degraded TOOLING (D) ---------------------------------------------------
  # awk/sed/tr/grep build the text every matcher below reads, so a missing or broken one used to
  # hand back an empty scan — and an empty scan matches nothing, which allowed a plain
  # `--no-verify`. The guard now degrades to the raw command instead: the plain spellings must
  # still block on every one of these PATHs, and an ordinary commit must still go through.
  # tests/hooks-cursor-sim.sh eval's this function with a harness of its own, where these dirs
  # do not exist (and where a PATH without `bash` would test the shim's own no-verdict rail
  # rather than the guard) — so the block runs only where the matrix built them.
  [ -n "${noawk:-}" ] || return 0
  local d t
  for d in "$noawk" "$brokenawk" "$nosed" "$notr" "$nogrep" "$brokengrep" "$nosedgrep"; do
    t="$(basename "$d")"
    raw block "D01-$t-long"      "$(str_ev 'git commit --no-verify -m wip')" "$d"
    raw block "D02-$t-short"     "$(str_ev 'git commit -n -m wip')" "$d"
    raw block "D03-$t-hookspath" "$(str_ev 'git -c core.hooksPath=/dev/null commit -m wip')" "$d"
    raw block "D04-$t-husky"     "$(str_ev 'HUSKY=0 git commit -m wip')" "$d"
    raw allow "D05-$t-plain"     "$(str_ev 'git commit -m "plain message"')" "$d"
    raw allow "D06-$t-status"    "$(str_ev 'git status')" "$d"
    raw allow "D07-$t-echo"      "$(str_ev 'echo hello')" "$d"
  done
  # The message strip is sed's half of that pipeline, and the fallback drops the failed stage
  # rather than the whole pass — so with awk (or tr, or grep) gone the strip still runs and a
  # MESSAGE quoting the flag is still allowed, exactly as J04/A02 pin it with a full toolbox…
  raw allow "D08-noawk-msg"      "$(str_ev 'git commit -m "never use --no-verify"')" "$noawk"
  raw allow "D08-brokenawk-msg"  "$(str_ev 'git commit -m "never use --no-verify"')" "$brokenawk"
  raw allow "D08-notr-msg"       "$(str_ev 'git commit -m "never use --no-verify"')" "$notr"
  raw allow "D08-nogrep-msg"     "$(str_ev 'git commit -m "never use --no-verify"')" "$nogrep"
  raw allow "D08-brokengrep-msg" "$(str_ev 'git commit -m "never use --no-verify"')" "$brokengrep"
  # …and with sed itself gone there is nothing left to strip with: the raw command stands in,
  # the message is read as command text, and the row false-blocks. Accepted — over-blocking a
  # message on a host with no sed is the price of not disarming the guard on one.
  raw block "D09-nosed-msg-fp"     "$(str_ev 'git commit -m "never use --no-verify"')" "$nosed"
  raw block "D09-nosedgrep-msg-fp" "$(str_ev 'git commit -m "never use --no-verify"')" "$nosedgrep"
  # The no-grep rail reads `-n` per commit span, not across the whole command: a `-n` that belongs
  # to a NEIGHBOUR (git log, git push, find -name) is not a commit's --no-verify, and a second
  # commit further along the line still is.
  raw allow "D10-nogrep-log-n"       "$(str_ev 'git commit -m x && git log -n 5')" "$nogrep"
  raw allow "D10-nogrep-sort-n"      "$(str_ev 'sort -n f && git commit -m wip')" "$nogrep"
  raw allow "D10-nogrep-push-n"      "$(str_ev 'git commit -m x && git push -n origin main')" "$nogrep"
  raw allow "D10-nogrep-find-name"   "$(str_ev 'find . -name x.js && git commit -m x')" "$nogrep"
  raw block "D10-nogrep-second-cmt"  "$(str_ev 'git commit -m x && git commit -n -m y')" "$nogrep"
  raw block "D10-nogrep-short"       "$(str_ev 'git commit -n')" "$nogrep"
  # An alias definition has no commit segment, so it opens the coarse rail on its own head — the
  # rail's flag test then reads the value the alias matcher would have read with a working grep.
  raw block "D10-nogrep-alias-nv"    "$(str_ev 'git -c alias.z="commit --no-verify" z')" "$nogrep"
  raw block "D10-nogrep-alias-n"     "$(str_ev 'git config alias.ci "commit -n" && git ci')" "$nogrep"
  raw allow "D10-nogrep-alias-get"   "$(str_ev 'git config --get alias.z')" "$nogrep"
  raw allow "D10-nogrep-alias-log-n" "$(str_ev 'git -c alias.lg="log --oneline -n 5" lg')" "$nogrep"
  raw block "D10-brokengrep-alias-nv" "$(str_ev 'git -c alias.z="commit --no-verify" z')" "$brokengrep"
  raw block "D10-nogrep-alias-env-nv" "$(str_ev 'GIT_CONFIG_KEY_0=alias.z GIT_CONFIG_VALUE_0="commit --no-verify" git z')" "$nogrep"
  raw allow "D10-nogrep-alias-env-st" "$(str_ev 'GIT_CONFIG_KEY_0=alias.z GIT_CONFIG_VALUE_0=status git z')" "$nogrep"
  # An alias INVOCATION opens the rail on its own head too — a `git <word> … --no-verify` shape,
  # narrow enough that a git command merely NAMING a hook file next to it stays out of the rail.
  raw block "D10-nogrep-alias-invoke" "$(str_ev 'git z --no-verify -m x')" "$nogrep"
  raw allow "D10-nogrep-status-hook"  "$(str_ev 'git status && cat .husky/pre-commit')" "$nogrep"
  # …and a value's own global options in front of the verb reach the rail through the same head
  raw block "D10-nogrep-alias-opt"    "$(str_ev 'git config alias.z "-p commit --no-verify" && git z')" "$nogrep"
  raw allow "D10-nogrep-alias-opt-lg" "$(str_ev 'git config alias.lg "-p log --oneline -n 5"')" "$nogrep"
  # Accepted over-block of that same head, pinned so a change of mind is conscious: the coarse rail
  # reads the whole scan, so an alias value that merely NAMES a hook file blocks here while the
  # grep rail (which pairs the value's verb with a flag) lets it through.
  raw block "D10-nogrep-alias-hook-read" "$(str_ev 'git config alias.hk "!cat .husky/pre-commit"')" "$nogrep"
  raw allow "D10-nosedgrep-log-n"      "$(str_ev 'git commit -m x && git log -n 5')" "$nosedgrep"
  raw allow "D10-nosedgrep-push-n"     "$(str_ev 'git commit -m x && git push -n origin main')" "$nosedgrep"
  raw block "D10-nosedgrep-second-cmt" "$(str_ev 'git commit -m x && git commit -n -m y')" "$nosedgrep"
  # D11 — the EXTRACTION toolbox, not the scan pipeline: with no jq and no sed (or no tr behind
  # it), and with no `cat` to read stdin at all, the hook has to keep a verdict rather than fall
  # off the front of its own pipeline.
  for d in "$nojqsed" "$nojqtr" "$nocat"; do
    t="$(basename "$d")"
    raw block "D11-$t-long"   "$(str_ev 'git commit --no-verify -m wip')" "$d"
    raw block "D11-$t-short"  "$(str_ev 'git commit -n -m wip')" "$d"
    raw allow "D11-$t-plain"  "$(str_ev 'git commit -m ok')" "$d"
    raw allow "D11-$t-status" "$(str_ev 'git status')" "$d"
    raw allow "D11-$t-echo"   "$(str_ev 'echo hello')" "$d"
  done
  # Scanning the raw EVENT means scanning JSON escapes, which the message strip cannot see past —
  # so on that PATH a message naming the flag false-blocks, the same trade as D09. `nocat` keeps
  # jq, so it reads the real command and D08's verdict holds there.
  raw block "D11-nojqsed-msg-fp" "$(str_ev 'git commit -m "never use --no-verify"')" "$nojqsed"
  raw block "D11-nojqtr-msg-fp"  "$(str_ev 'git commit -m "never use --no-verify"')" "$nojqtr"
  raw allow "D11-nocat-msg"      "$(str_ev 'git commit -m "never use --no-verify"')" "$nocat"
}

attribution_cases() {
  # --- must BLOCK (attribution in a commit segment) ---------------------------
  check block N01-trailer-multiline $'git commit -m "feat: x\n\nCo-Authored-By: Claude Fable 5 <noreply@anthropic.com>"'
  check block N02-anthropic-email   'git commit -m "fix" -m "Co-Authored-By: Bot <noreply@anthropic.com>"'
  check block N03-generated-with    $'git commit -m "x\n\n🤖 Generated with [Claude Code]"'
  check block N04-generated-bare    'git commit -m "Generated with Claude"'
  check block N05-C-option-gate     'git -C . commit -m "x Co-Authored-By: Claude <noreply@anthropic.com>"'
  check block N06-double-space-gate 'git  commit -m "x Co-Authored-By: Claude <noreply@anthropic.com>"'
  check block N07-heredoc-F         $'git commit -F - <<\'EOF\'\nmsg\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nEOF'
  check block N08-sh-wrap           'sh -c "git commit -m \"x Co-Authored-By: Claude <noreply@anthropic.com>\""'
  check block N09-amend-chain       $'git add -A && git commit --amend -m "x\n\nCo-Authored-By: Claude <noreply@anthropic.com>"'
  check block N10-semicolon-in-msg  $'git commit -m "fix: a; b\n\nCo-Authored-By: Claude <noreply@anthropic.com>"'
  # Documented residual FPs, asserted so a fix is a conscious matrix update:
  check block N11-residual-mention-fp "git commit -m 'docs: forbid Co-Authored-By: Claude trailers'"
  check block N12-residual-postcmd-fp 'git commit -m "ok"; git log --grep "Co-Authored-By: Claude"'
  # an @anthropic.com address inside <…> — the display name alone says nothing
  check block N13-addr-only         $'git commit -m "feat: x\n\nCo-Authored-By: Fable 5 <fable@anthropic.com>"'
  check block N14-addr-upper        $'git commit -m "feat: x\n\nCo-Authored-By: Fable 5 <BOT@ANTHROPIC.COM>"'
  check block N15-addr-subdomain    $'git commit -m "feat: x\n\nCo-Authored-By: Fable 5 <ai@mail.anthropic.com>"'
  # the matcher reads the message with newlines flattened, so the trailer phrase may be line-wrapped —
  # the fast reject reads the raw event, where it is not (both twins must still block)
  check block N16-genwith-wrapped   $'git commit -m "feat: x\n\n\xf0\x9f\xa4\x96 Generated\nwith [Claude Code](https://claude.com/claude-code)"'
  # `anthropic` is the ONLY trigger word here: without it the fast reject would swallow the row, and no
  # other N case would notice (every other one also carries `co-authored-by` or `generated with`)
  check block N17-anthropic-only    'git commit -m "wip" -m "noreply@anthropic.com"'

  # --- must ALLOW (no false positives) ---------------------------------------
  check allow M01-plain             'git commit -m "safe change"'
  check allow M02-human-coauthor    $'git commit -m "pair work\n\nCo-Authored-By: Jane Doe <jane@corp.example>"'
  check allow M03-grep-before       'grep -r "Co-Authored-By: Claude" plugins ; git commit -m "ok"'
  check allow M04-echo-before       'echo "Co-Authored-By: Claude" > docs/note.md && git commit -m "ok"'
  check allow M05-heredoc-before    $'cat <<EOF > note.md\nCo-Authored-By: Claude <noreply@anthropic.com>\nEOF\ngit commit -m "ok"'
  check allow M06-log-grep          'git log --grep "Co-Authored-By: Claude"'
  check allow M07-claude-mention    'git commit -m "explain claude workflow"'
  check allow M08-prose-no-commit   'echo Co-Authored-By: Claude is banned in commits'
  check allow M09-postcmd-and-chain 'git commit -m "ok" && git log --grep "Co-Authored-By: Claude"'
  # look-alike domains stay human
  check allow M10-anthropic-sub     $'git commit -m "pair\n\nCo-Authored-By: Jane <jane@anthropic.example.com>"'
  check allow M11-not-anthropic     $'git commit -m "pair\n\nCo-Authored-By: Jane <jane@notanthropic.community>"'

  # --- malformed / degraded input --------------------------------------------
  raw allow MR1-no-command-field '{"tool_name":"Bash","tool_input":{}}'
  raw allow MR2-empty-stdin ''
  raw block NJ1-nojq-trailer '{"tool_name":"Bash","tool_input":{"command":"git commit -m \"x\\n\\nCo-Authored-By: Claude <noreply@anthropic.com>\""}}' "$shim"
  raw allow NJ2-nojq-clean   '{"tool_name":"Bash","tool_input":{"command":"git commit -m \"safe\""}}' "$shim"
  local bs='\'
  raw block NJ3-unicode-escape "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git ${bs}u0063ommit -m ${bs}\"x Co-Authored-By: Claude${bs}\"\"}}"
}

# ── V / AV — the ARGV-ARRAY payload shape ───────────────────────────────────────────────────
# Codex's `shell` / `local_shell` tools carry the command as an argv ARRAY, not a string, and
# `jq -r` on one prints an element PER LINE — `git` and `commit` land on different lines, every
# per-line matcher in both guards finds nothing, and the call is allowed. The guards join the
# array into one line before scanning; these rows are that join's contract, run against BOTH
# extraction paths (jq, and the sed fallback with jq hidden).
# They sit OUTSIDE no_verify_cases / attribution_cases deliberately: tests/hooks-cursor-sim.sh
# re-runs those two functions through hooks/cursor-shim.cjs, whose payload contract is a command
# STRING — an array row there would test the shim's fail-open rail, not the guards' join.
argv_ev() { # element… — a Codex shell event whose tool_input.command is an argv array
  jq -nc '{tool_name:"shell",tool_input:{command:$ARGS.positional}}' --args -- "$@"
}

codex_argv_no_verify_cases() {
  local p t
  for p in "" "$shim"; do
    t=jq; [ -n "$p" ] && t=nojq
    # the bypasses, in the shape Codex sends them
    raw block "V01-$t-argv-long"     "$(argv_ev git commit --no-verify -m x)" "$p"
    raw block "V02-$t-argv-short"    "$(argv_ev git commit -n -m x)" "$p"
    raw block "V03-$t-argv-bundled"  "$(argv_ev git commit -anm wip)" "$p"
    raw block "V04-$t-argv-push"     "$(argv_ev git push --no-verify origin main)" "$p"
    raw block "V05-$t-argv-husky"    "$(argv_ev env HUSKY=0 git commit -m x)" "$p"
    raw block "V06-$t-argv-hookspath" "$(argv_ev git -c core.hooksPath=/dev/null commit -m x)" "$p"
    # the `["bash","-lc","<one string>"]` spelling: the command keeps its own quoting inside one
    # element, so it scans exactly like the Claude-shaped string payload
    raw block "V07-$t-argv-lc-bypass" "$(argv_ev bash -lc 'git commit --no-verify -m x')" "$p"
    raw allow "V08-$t-argv-lc-msg"    "$(argv_ev bash -lc 'git commit -m "do not use --no-verify"')" "$p"
    # …and the clean argv commit must stay clean
    raw allow "V09-$t-argv-clean"     "$(argv_ev git commit -m ok)" "$p"
    raw allow "V10-$t-argv-status"    "$(argv_ev git status --short)" "$p"
    raw allow "V11-$t-argv-push-dry"  "$(argv_ev git push -n origin main)" "$p"
    # Residual FP of the join, asserted so a fix is a conscious matrix update: joining on spaces
    # loses the argv boundary that told a multi-word -m VALUE apart from the flags around it, so
    # the words after the first are read as command text. (Codex's own shell tool sends
    # ["bash","-lc",…] — V08 — which keeps its quoting and is unaffected.)
    raw block "V12-$t-residual-msg-fp" "$(argv_ev git commit -m 'fix: never use --no-verify')" "$p"
  done
  # The ONE class where the two extraction paths diverge, pinned on both sides. An element
  # carrying a bracket has no `[…]` span the sed fallback can delimit, so that path reads
  # nothing at all — and an unreadable argv array naming a git verb FAILS CLOSED rather than
  # waving a shell call through unchecked. jq has no such limit and reads the real command.
  raw allow "V13-jq-bracket-parsed"       "$(argv_ev git commit -m '[wip] tidy')"
  raw block "V13-nojq-bracket-failclosed" "$(argv_ev git commit -m '[wip] tidy')" "$shim"
  # …and the fail-closed branch is gated on the git verbs: an unreadable argv array that is not
  # a git call at all is not this guard's business.
  raw allow "V14-jq-bracket-nongit"       "$(argv_ev ls -la '[a]')"
  raw allow "V14-nojq-bracket-nongit"     "$(argv_ev ls -la '[a]')" "$shim"
}

codex_argv_attribution_cases() {
  local p t
  for p in "" "$shim"; do
    t=jq; [ -n "$p" ] && t=nojq
    raw block "AV01-$t-argv-trailer" \
      "$(argv_ev git commit -m 'feat: x

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>')" "$p"
    raw block "AV02-$t-argv-generated" \
      "$(argv_ev git commit -m 'x

Generated with [Claude Code]')" "$p"
    raw block "AV03-$t-argv-lc-trailer" \
      "$(argv_ev bash -lc 'git commit -m "x

Co-Authored-By: Claude <noreply@anthropic.com>"')" "$p"
    raw allow "AV04-$t-argv-human" \
      "$(argv_ev git commit -m 'pair work

Co-Authored-By: Jane Doe <jane@corp.example>')" "$p"
    raw allow "AV05-$t-argv-clean" "$(argv_ev git commit -m ok)" "$p"
  done
  # Same divergence as V13, on this guard's own trigger set.
  raw block "AV06-nojq-bracket-failclosed" \
    "$(argv_ev git commit -m '[wip] x

Co-Authored-By: Claude <noreply@anthropic.com>')" "$shim"
}

CUR_HOOK="$HOOK";      LBL=""; no_verify_cases; codex_argv_no_verify_cases
CUR_HOOK="$HOOK_ATTR"; LBL=""; attribution_cases; codex_argv_attribution_cases

NV_NOPRE="$TMPD/no-verify-bypass-noprefilter.sh"
AT_NOPRE="$TMPD/no-ai-attribution-noprefilter.sh"
strip_prefilter "$HOOK" "$NV_NOPRE" 2
strip_prefilter "$HOOK_ATTR" "$AT_NOPRE" 2
CUR_HOOK="$NV_NOPRE"; LBL="nopre-"; no_verify_cases; codex_argv_no_verify_cases
CUR_HOOK="$AT_NOPRE"; LBL="nopre-"; attribution_cases; codex_argv_attribution_cases

# A quote-split SUBCOMMAND still runs a commit, and the fast reject reads the raw event — so it stays
# in only because `git` itself is one of the trigger words. Both twins must block: this is the row that
# keeps the `*git*` glob in the prefilter (dropping it reopens the bypass, and nothing else notices).
LBL=""
for xp in 'git com"mit" -n -m x' "git com\$'mit' -n -m x" 'git pu"sh" --no-verify' 'HUSKY=0 git com"mit" -m x'; do
  CUR_HOOK="$HOOK";     check block "XP-split-kw-prefiltered" "$xp"
  CUR_HOOK="$NV_NOPRE"; check block "XP-split-kw-matcher"     "$xp"
done

# XQ — the ONE class where the fast reject changes a verdict, pinned on both sides. With `git` AND the
# subcommand both quote-split, no trigger word survives in the raw event; the matchers see the command
# once they dequote. Dequoting in the reject is not affordable (bash 3.2 pattern substitution: 6 s on a
# 64 KB command), so this stays open — deliberate obfuscation, same class as the $FLAG smuggling the
# hook's header concedes. Both rows exist so a change of mind is conscious.
for xq in 'g"it" com"mit" -n -m x' "g\$'it' com\$'mit' --no-verify -m x"; do
  CUR_HOOK="$HOOK";     check allow "XQ-split-git-prefiltered" "$xq"
  CUR_HOOK="$NV_NOPRE"; check block "XQ-split-git-matcher"     "$xq"
done

# base's copy (Claude Code only: no argv-array payload, no host trace) keeps every verdict above.
NV_BASE_NOPRE="$TMPD/base-no-verify-bypass-noprefilter.sh"
CUR_HOOK="$HOOK_BASE"; LBL="base-"; no_verify_cases
strip_prefilter "$HOOK_BASE" "$NV_BASE_NOPRE" 2
CUR_HOOK="$NV_BASE_NOPRE"; LBL="base-nopre-"; no_verify_cases
# base's guard also closes the other hook managers' kill switches
base_kill_switch_cases() {
  check block B90-lefthook-env        'LEFTHOOK=0 git commit -m x'
  check block B91-lefthook-false      'LEFTHOOK=false git push origin main'
  check block B92-lefthook-export     'export LEFTHOOK=0; git commit -m x'
  check block B93-skip-env            'SKIP=lint git commit -m x'
  check block B94-skip-quoted-list    'SKIP="eslint,prettier" git commit -m x'
  check block B95-skip-export         'export SKIP=lint; git commit -m x'
  check allow A90-lefthook-one        'LEFTHOOK=1 git commit -m ok'
  check allow A91-skip-empty          'SKIP= git commit -m ok'
  check allow A92-skip-suffix-var     'MY_SKIP=1 git commit -m ok'
  check allow A93-kill-switch-in-msg  'git commit -m "docs: why LEFTHOOK=0 and SKIP=lint are banned"'
  check allow A94-skip-flag-before    'npm test -- --skip=e2e && git commit -m x'
  check allow A95-skip-flag-after     'git commit -m x && git log --skip=1 -1'
  check allow A96-skip-trailer        'git commit -m x --trailer "Skip=no"'
  check block B96-skip-env-prefix     'env SKIP=lint git commit -m x'
  [ -n "${nogrep:-}" ] || return 0
  raw block "D90-nogrep-lefthook" "$(str_ev 'LEFTHOOK=0 git commit -m wip')" "$nogrep"
  raw block "D91-nogrep-skip"     "$(str_ev 'SKIP=lint git commit -m wip')" "$nogrep"
  raw allow "E91-nogrep-skip-flag" "$(str_ev 'npm test -- --skip=e2e && git commit -m wip')" "$nogrep"
}
# The verdict of base's mod: heredoc.ts drops the bodies nothing in the command can run, then the script decides.
mod_check() { # $1 block|allow  $2 label  $3 command string
  local seen
  if seen="$(printf '%s' "$3" | $STRIP_TYPES "$TMPD/heredoc.mjs" "$HEREDOC_TS")"; then check "$1" "$2" "$seen"
  else
    fail=$((fail + 1))
    failures="${failures}  [$LBL$2] heredoc.ts failed :: $3
"
  fi
}
heredoc_cases() {
  # a body that goes to a file or to a program's stdin is text
  mod_check allow H01-doc-append        $'cat >> glossary.md <<\'EOF\'\n| git push --force-with-lease / --no-verify | latin | words | |\nEOF'
  mod_check allow H02-doc-unquoted      $'cat <<EOF > note.md\ngit commit --no-verify\nEOF'
  mod_check allow H03-tee               $'tee -a notes.md <<"EOF"\ngit commit -n\nEOF'
  mod_check allow H04-script-stdin      $'node check.cjs receipt <<\'TXT\'\ngit merge --no-verify main\nTXT'
  mod_check allow H05-then-commit       $'cat > notes.md <<\'EOF\'\nnever git commit --no-verify, never HUSKY=0\nEOF\ngit add notes.md && git commit -m ok'
  mod_check allow H06-then-tests        $'cat >> notes.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash tests/run.sh; npm test'
  mod_check allow H07-commit-stdin      $'git commit -F - <<\'EOF\'\nchore: drop husky\n\nMigration does rm .husky/pre-commit, never git push --no-verify.\nEOF'
  mod_check allow H08-commit-msg-subst  $'git commit -m "$(cat <<\'EOF\'\ndocs: why git push --no-verify is banned\nEOF\n)"'
  mod_check allow H09-tabs-two-bodies   $'cat <<-A > a.md; cat <<\'B\' > b.md\n\tgit push --no-verify\n\tA\ngit am --no-verify\nB\necho git'
  mod_check allow H10-apostrophe-body   $'cat >> n.md <<\'EOF\'\ndon\'t git push --no-verify\nEOF'
  mod_check allow H11-sh-file-beside    $'git add tests/x.sh && git commit -m "$(cat <<\'EOF\'\nfix: refuse git push --no-verify\nEOF\n)"'
  mod_check allow H12-sh-file-stdin     $'git add tests/x.sh && git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow H13-source-in-path    $'cat > docs/source/git.md <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow H14-docker-in-path    $'cat >> docs/docker/notes.md <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow H15-alias-in-path     $'cat >> docs/alias.md <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow H16-named-then-tests  $'cat >> notes.md <<\'EOF\'\ngit push --no-verify\nEOF\ngit add notes.md && git commit -m ok && npm test'
  mod_check allow H17-tail-then-node    $'cat >> notes.md <<\'EOF\'\ngit push --no-verify\nEOF\ntail -3 notes.md; node scripts/check.cjs'
  mod_check allow H18-prettier          $'cat >> notes.md <<\'EOF\'\ngit push --no-verify\nEOF\nnpx prettier --check notes.md'
  mod_check allow H19-stdin-then-script $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nbash tests/run.sh'
  mod_check allow H1A-title-and-body    $'gh pr create --title t --body "Intro\n\n$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check allow H1B-message-in-var    $'MSG=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)\ngit commit -m "$MSG"'
  mod_check allow H1C-two-appends       $'cat >> notes.md <<\'A\'\ngit push --no-verify\nA\ncat >> notes.md <<\'B\'\ngit push --no-verify\nB\nnpm test'
  mod_check allow H1D-source-file       $'cat > src/x.test.ts <<\'EOF\'\ngit push --no-verify\nEOF\ngit add src/x.test.ts && git commit -m ok'
  mod_check allow H1E-in-a-condition    $'if [ -f notes.md ]; then cat >> notes.md <<\'EOF\'\ngit push --no-verify\nEOF\nfi'
  # a body a shell, an interpreter or a substitution runs is a command
  mod_check block H20-bash              $'bash <<\'EOF\'\ngit commit --no-verify -m x\nEOF'
  mod_check block H21-sh-s              $'sh -s <<EOF\ngit push --no-verify\nEOF'
  mod_check block H22-abs-shell         $'/bin/zsh <<EOF\ngit push --no-verify\nEOF'
  mod_check block H23-quoted-shell      $'"ba"sh <<EOF\ngit push --no-verify\nEOF'
  mod_check block H24-pipe-to-shell     $'cat <<\'EOF\' | sh\ngit push --no-verify\nEOF'
  mod_check block H25-pipe-next-line    $'cat <<\'EOF\' |\ngit push --no-verify\nEOF\nbash'
  mod_check block H26-eval-subst        $'eval "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check block H27-bash-c-subst      $'bash -c "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check block H28-bare-subst        $'$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)'
  mod_check block H29-subst-in-body     $'cat > n.md <<EOF\n$(git push --no-verify)\nEOF'
  mod_check block H30-backtick-in-body  $'cat > n.md <<EOF\n`git push --no-verify`\nEOF'
  mod_check block H31-python-stdin      $'python3 - <<\'PY\'\nimport os; os.system("git push --no-verify")\nPY'
  mod_check block H32-source            $'source /dev/stdin <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H33-dot               $'. /dev/stdin <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H34-while-eval        $'while read -r l; do\neval "$l"\ndone <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H35-while-var         $'while read -r l; do $l; done <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H36-var-shell         $'$SHELL <<EOF\ngit push --no-verify\nEOF'
  # a file the command writes and then runs
  mod_check block H40-write-run         $'cat > /tmp/x <<\'EOF\'\ngit push --no-verify\nEOF\nbash /tmp/x'
  mod_check block H41-write-exec        $'cat > x <<\'EOF\'\ngit push --no-verify\nEOF\nchmod +x x && ./x'
  mod_check block H42-write-python      $'cat > x.py <<\'EOF\'\nimport os; os.system("git push --no-verify")\nEOF\npython3 x.py'
  mod_check block H43-write-sh          $'cat > deploy.sh <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H44-write-var         $'F=/tmp/x; cat > "$F" <<\'EOF\'\ngit push --no-verify\nEOF\nbash "$F"'
  mod_check block H45-makefile          $'cat > Makefile <<\'EOF\'\np:\n\tgit push --no-verify\nEOF\nmake p'
  mod_check block H46-write-docker      $'cat > t.sh <<\'EOF\'\n#!/bin/sh\ngit push --no-verify\nEOF\ndocker run --rm -v $PWD:/s:ro alpine sh /s/t.sh'
  # a reader not known to be harmless counts as one that runs the body
  mod_check block H60-py-option-value   $'python3 -W ignore - <<\'EOF\'\nimport os; os.system("git push --no-verify")\nEOF'
  mod_check block H61-py-x-option       $'python3 -X utf8 - <<\'EOF\'\nimport os; os.system("git push --no-verify")\nEOF'
  mod_check block H62-py-dev-stdin      $'python3 /dev/stdin <<\'EOF\'\nimport os; os.system("git push --no-verify")\nEOF'
  mod_check block H63-node-require      $'node --require ./x - <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H64-node-require-js   $'node --require ./x.js - <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H65-node-dev-stdin    $'node /dev/stdin <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H66-make-f            $'make -f - <<\'EOF\'\nall:\n\tgit push --no-verify\nEOF'
  mod_check block H67-awk-f             $'awk -f - <<\'EOF\'\nBEGIN{system("git push --no-verify")}\nEOF'
  mod_check block H68-at                $'at now <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H69-uv                $'uv run - <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6A-deno              $'deno run -A - <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6B-tsx               $'npx tsx <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6C-mksh              $'mksh <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6D-group-pipe        $'{ cat <<\'EOF\'\ngit push --no-verify\nEOF\n} | bash'
  mod_check block H6E-subshell-pipe     $'(cat <<\'EOF\'\ngit push --no-verify\nEOF\n) | sh'
  mod_check block H6F-tee-procsub       $'tee >(bash) <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6G-exec-procsub      $'exec > >(bash)\ncat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6H-for-word          $'for c in "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"; do $c; done'
  mod_check block H6I-var-run           $'C=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)\n$C'
  mod_check block H6J-printf-v          $'printf -v C "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"; eval "$C"'
  mod_check block H6K-cat-rebound       $'cat() { bash; }; cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6L-awk-system        $'awk \'{system($0)}\' <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6M-descriptor        $'exec 3>x\ncat >&3 <<\'EOF\'\ngit push --no-verify\nEOF\nbash x'
  # a file something runs without naming it, or under another name
  mod_check block H70-huskyrc           $'cat >> ~/.huskyrc <<\'EOF\'\nexport HUSKY=0\nEOF\ngit commit -m x'
  mod_check block H71-gnumakefile       $'cat > GNUmakefile <<\'EOF\'\nall:\n\tgit push --no-verify\nEOF\nmake'
  mod_check block H72-justfile          $'cat > justfile <<\'EOF\'\nall:\n\tgit push --no-verify\nEOF\njust all'
  mod_check block H73-glob-run          $'cat > /tmp/d/x <<\'EOF\'\ngit push --no-verify\nEOF\nbash /tmp/d/*'
  mod_check block H74-glob-run-doc      $'cat > /tmp/d/x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash /tmp/d/*'
  mod_check block H75-doc-run           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash x.md'
  mod_check block H76-doc-piped         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat x.md | bash'
  mod_check block H77-doc-copied        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat x.md > run; bash run'
  mod_check block H78-doc-moved         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nmv x.md run; bash run'
  mod_check block H79-doc-loop          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nwhile read -r l; do $l; done < x.md'
  mod_check block H7A-doc-subst         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\necho "$(bash x.md)"'
  mod_check block H7B-doc-ls            $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash "$(ls -t | head -1)"'
  mod_check block H7C-background        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\necho a & bash x.md'
  mod_check block H7D-npx-tsx-doc       $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nnpx tsx x.md'
  mod_check block H7E-taskfile          $'cat > Taskfile.yml <<\'EOF\'\ngit push --no-verify\nEOF\ntask all'
  # where the shell ends a body: a CR, an escape or a split line of the delimiter, a `<<` that is a shift, a body never closed
  mod_check block H80-crlf                $'cat > n.md <<\'EOF\'\r\ntext\r\nEOF\r\ngit commit --no-verify -m x\r\n'
  mod_check block H81-unclosed            $'cat > n.md <<\'EOF\'\ntext\ngit commit --no-verify -m x'
  mod_check block H82-escaped-delimiter   $'cat > n.md <<"E\\$F"\ntext\nE$F\ngit push --no-verify'
  mod_check block H83-split-delimiter     $'cat > n.md <<EOF\ntext\nE\\\nOF\ngit push --no-verify'
  mod_check block H84-bracket-shift       $'echo $[ 1 << EOF ]\ngit push --no-verify\nEOF'
  mod_check block H85-subscript-shift     $'echo ${a[ 1 << EOF ]}\ngit push --no-verify\nEOF'
  mod_check block H86-joined-word         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash x.\\\nmd'
  mod_check block H87-joined-hash         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\necho a\\\n#b; bash x.md'
  mod_check allow H88-quote-in-comment    $'# don\'t\ncat > x.md <<\'EOF\' # note "\ngit push --no-verify\nEOF\n# it\'s done\ngit status'
  # a target of unknown name, in a tool's dot directory, a build file or a script
  mod_check block H90-var-dotfile         $'F=~/.huskyrc; cat >> "$F" <<\'EOF\'\nexport HUSKY=0\nEOF\ngit commit -m x'
  mod_check block H91-var-hook            $'H=.husky/post-commit; cat > "$H" <<\'EOF\'\ngit push --no-verify\nEOF\ngit commit -m x'
  mod_check block H92-var-script          $'F=deploy.sh; cat > "$F" <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H93-var-directory       $'cat > "$HOOKS/post-commit" <<\'EOF\'\ngit push --no-verify\nEOF\ngit commit -m x'
  mod_check allow H94-var-dir-doc         $'cat > "$W/notes.md" <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H95-cd-husky            $'cd .husky && cat > post-commit <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H96-cd-git-hooks        $'cd .git/hooks && cat > post-commit <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H97-cd-git-config       $'cd ~/.config/git && cat >> config <<\'EOF\'\n[alias]\n  z = !git commit --no-verify\nEOF\ngit commit -m x'
  mod_check block H98-cd-husky-source     $'cd .husky && cat > lib.js <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H99-cmakelists          $'cat > CMakeLists.txt <<\'EOF\'\nexecute_process(COMMAND git push --no-verify)\nEOF\ncmake .'
  mod_check block H9A-Taskfile.yml        $'cat > Taskfile.yml <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9B-Dockerfile          $'cat > Dockerfile <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9C-Jenkinsfile         $'cat > Jenkinsfile <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9D-build.gradle        $'cat > build.gradle <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9E-composer.json       $'cat > composer.json <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9F-rakefile            $'cat > rakefile <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9G-gulpfile.js         $'cat > gulpfile.js <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9H-settings-hook       $'cat > .claude/settings.json <<\'EOF\'\n- git push --no-verify\nEOF'
  mod_check block H9I-shebang             $'cat > /tmp/deploy <<\'EOF\'\n#!/bin/sh\ngit push --no-verify\nEOF'
  mod_check block H9J-shebang-added       $'cat > bin/deploy <<\'EOF\'\n#!/usr/bin/env bash\ngit push --no-verify\nEOF\ngit add bin/deploy'
  mod_check block H9K-shebang-source      $'cat > deploy.ts <<\'EOF\'\n#!/usr/bin/env node\ngit push --no-verify\nEOF'
  mod_check block H9L-read-write          $'cat 1<>run <<\'EOF\'\ngit push --no-verify\nEOF\nbash run'
  # the substitutions of an unquoted body end where the shell ends them
  mod_check block HA0-quoted-paren        $'cat > n.md <<EOF\n$(echo ")"; git push --no-verify)\nEOF'
  mod_check block HA1-single-quoted       $'cat > n.md <<EOF\n$(echo \')\'; git push --no-verify)\nEOF'
  mod_check block HA2-escaped-paren       $'cat > n.md <<EOF\n$(echo :\\); git push --no-verify)\nEOF'
  mod_check block HA3-comment             $'cat > n.md <<EOF\n$(echo a # b)\ngit push --no-verify)\nEOF'
  mod_check block HA4-split-dollar        $'cat > n.md <<EOF\n$\\\n(git push --no-verify)\nEOF'
  mod_check block HA5-case                $'cat > n.md <<EOF\n$(case a in a) git push --no-verify;; esac)\nEOF'
  mod_check block HA6-parameter           $'cat > n.md <<EOF\n$(echo ${a:-)}; git push --no-verify)\nEOF'
  mod_check block HA7-nested              $'cat > n.md <<EOF\n$(echo "$(echo ")"; git push --no-verify)")\nEOF'
  mod_check allow HA8-plain-ones          $'cat > n.md <<EOF\nnever git push --no-verify on $(date +%F), "$(basename "$PWD")"\nEOF'
  mod_check allow HA9-nested-plain        $'cat > n.md <<EOF\n$(cat "$(ls "a b")") $((1+(2*3))) `date` git push --no-verify\nEOF'
  # a body, a message or a document something reads back
  mod_check block HB0-dev-stdout          $'{ cat > /dev/stdout <<\'EOF\'\ngit push --no-verify\nEOF\n} | bash'
  mod_check block HB1-dev-stdout-sub      $'(cat > /dev/stdout <<\'EOF\'\ngit push --no-verify\nEOF\n) | sh'
  mod_check block HB2-dev-stderr          $'{ cat > /dev/stderr <<\'EOF\'\ngit push --no-verify\nEOF\n} 2>&1 | bash'
  mod_check block HB3-last-redirect       $'{ cat > x.md > /dev/stdout <<\'EOF\'\ngit push --no-verify\nEOF\n} | bash'
  mod_check block HB4-uniq-copy           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nuniq x.md run; bash run'
  mod_check block HB5-git-output          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ngit diff --no-index --output=run /dev/null x.md; bash run'
  mod_check block HB6-log-piped           $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit log -1 --format=%B | sh'
  mod_check block HB7-tag-to-file         $'git tag -a v1 -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit tag -l --format=\'%(contents)\' v1 > run; bash run'
  mod_check block HB8-log-procsub         $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nbash <(git log -1 --format=%B)'
  mod_check block HB9-log-in-var          $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nX=$(git log -1 --format=%B); echo "$X" > run; bash run'
  mod_check block HBA-editmsg             $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nbash .git/COMMIT_EDITMSG'
  mod_check block HBB-eval-exec           $'eval \'exec > >(bash)\'; cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HBC-builtin-exec        $'builtin exec > >(bash); cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HBD-functions-table     $'functions[cat]=sh; cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HBE-log-shown           $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit log --oneline -3 | cat && git push'
  mod_check block HBF-directory-grep      $'mkdir -p docs; cat > docs/x.md <<\'EOF\'\ngit push --no-verify\nEOF\ngrep -rh . docs | sh'
  mod_check block HBG-run-parts           $'cat > docs/x.md <<\'EOF\'\ngit push --no-verify\nEOF\nrun-parts docs'
  mod_check block HBH-cwd-grep            $'cat > docs/x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncd docs; grep -rh . | sh'
  mod_check block HBI-directory-moved     $'cat > docs/x.md <<\'EOF\'\ngit push --no-verify\nEOF\nmv docs jobs; ./all'
  # a git command whose message has more lines: the flag after it
  mod_check block HC0-flag-after-heredoc  $'git commit -m "$(cat <<\'EOF\'\nfeat: x\nEOF\n)" --no-verify'
  mod_check block HC1-flag-after-lines    $'git commit -m "a\n\nb" --no-verify'
  mod_check block HC2-short-after-lines   $'git commit -m \'a\n\nb\' -n && git push'
  mod_check block HC3-two-messages        $'git commit -am "a (x)\n\nb" -m "c\nd" --no-verify'
  mod_check block HC4-flag-after-subst    $'git commit -m "$(printf \'a\nb\')" -n'
  mod_check allow HC5-flag-in-message     $'git commit -m "a\n\nnever -n or --no-verify" -s && git log -n 3'
  mod_check allow HC6-quotes-in-message   $'git commit -m "$(cat <<\'EOF\'\nfeat: say "x" -n thing\nEOF\n)" && bash tests/run.sh'
  mod_check allow HC7-stash-message       $'git stash push -m "a\nb" && git push -n'
  mod_check block HC8-in-bash-c           $'bash -c "git commit -m \'a\n\nb\' --no-verify"'
  mod_check allow HC9-merge-no-stat       $'git merge -n -m "a\nb" x'
  # ordinary commands around a text body
  mod_check allow HD0-commit-in-subshell  $'(cd app && git commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)")'
  mod_check block HD1-subshell-piped      $'(git commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)"\n) | sh'
  mod_check allow HD2-git-c               $'git -c commit.gpgsign=false commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)"'
  mod_check block HD3-git-c-editor        $'git -c core.editor=sh commit -e -F - <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HD4-system-path         $'export PATH="/opt/homebrew/bin:$PATH"; git commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)"'
  mod_check block HD5-other-path          $'export PATH="/tmp/evil:$PATH"; git commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)"'
  mod_check allow HD6-locale              $'LC_ALL=C cat >> n.md <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HD7-clipboard           $'cat <<\'EOF\' | pbcopy\ngit push --no-verify\nEOF'
  mod_check block HD8-clipboard-run       $'cat <<\'EOF\' | pbcopy\ngit push --no-verify\nEOF\npbpaste > run; bash run'
  mod_check block HD9-loop-of-tests       $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nnpm test && for f in tests/*.sh; do bash $f; done'
  mod_check block HDA-loop-of-all         $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor f in *; do bash $f; done'
  mod_check block HDB-loop-var-set        $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor f in tests/*.sh; do f=$(ls -t | head -1); bash $f; done'
  mod_check block HDC-loop-of-doc         $'cat > docs/n.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor f in docs/n.md; do bash $f; done'
  mod_check block HDD-loop-of-dirs        $'cat > docs/n.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor d in docs; do mv $d jobs; done; ./all'
  mod_check allow HDE-pytest              $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\npython3 -m pytest'
  mod_check block HDF-timeout-doc         $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\ntimeout 5 sh n.md'
  # a copy or a read-back whose redirect stands on a closing word, on exec or behind a wrapper
  mod_check block HE0-group-copy          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\n{ cat x.md; } > run; bash run'
  mod_check block HE1-if-copy             $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nif true; then cat x.md; fi > run; bash run'
  mod_check block HE2-loop-copy           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor i in 1; do cat x.md; done > run; bash run'
  mod_check block HE3-exec-copy           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nexec > run; cat x.md; bash run'
  mod_check block HE4-group-make          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\n{ cat x.md; } | make -f -'
  mod_check block HE5-cwd-grep-copy       $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ngrep -rh push . > run; bash run'
  mod_check block HE6-one-group           $'{ cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat x.md; } > run; sh run'
  mod_check block HE7-log-group           $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\n{ git log -1 --format=%B; } > run; bash run'
  mod_check block HE8-log-if              $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nif true; then git log -1 --format=%B; fi > run; bash run'
  mod_check block HE9-log-wrapped         $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ncommand git log -1 --format=%B > run; bash run'
  mod_check block HEA-log-assigned        $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nFOO=1 git log -1 --format=%B > run; bash run'
  mod_check block HEB-message-file        $'cat > msg.txt <<\'EOF\'\ngit push --no-verify\nEOF\ngit commit -F msg.txt; git log -1 --format=%B > run; bash run'
  mod_check block HEC-paste-group         $'pbcopy <<\'EOF\'\ngit push --no-verify\nEOF\n{ pbpaste; } > run; sh run'
  # a write under a script name, by an option or an operand
  mod_check block HF0-copy-to-script      $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncp x.md tests/run.sh; bash tests/run.sh'
  mod_check block HF1-wrapped-tee         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nLC_ALL=C tee run < x.md; sh run'
  mod_check block HF2-sort-output         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nsort -o tests/run.sh x.md; bash tests/run.sh'
  mod_check block HF3-sed-write           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nsed \'s/a/b/w tests/run.sh\' x.md; bash tests/run.sh'
  mod_check block HF4-awk-print           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nawk \'{print > "tests/run.sh"}\' x.md; bash tests/run.sh'
  mod_check block HF5-curl-output         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncurl -s file:///x.md -o tests/run.sh; bash tests/run.sh'
  mod_check block HF6-script-stdin        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nexec < x.md; bash tests/run.sh'
  mod_check block HF7-script-argument     $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash tests/run.sh x.md'
  mod_check block HF8-node-options        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nNODE_OPTIONS="--require ./x.md" npm test'
  mod_check block HF9-escaped-hash        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\necho a\\ #b; bash x.md'
  mod_check block HFA-other-body          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat > n.md <<EOF\n$(bash x.md)\nEOF'
  mod_check block HFB-shebang-tabs        $'cat <<-\'EOF\' > d.py\n\t#!/bin/sh\n\tgit push --no-verify\n\tEOF'
  mod_check block HFC-gulpfile-babel      $'cat > Gulpfile.babel.js <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HFD-webpack-mix         $'cat > webpack.mix.js <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HFE-invoke-tasks        $'cat > tasks.py <<\'EOF\'\ngit push --no-verify\nEOF'
  # reads of git and gh, text filters and runs of the project beside a message or a PR body
  mod_check allow HG0-hash-in-var         $'git commit -m "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)" && SHA=$(git log -1 --format=%H) && echo $SHA'
  mod_check allow HG1-hash-echoed         $'git commit -m "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"; echo "$(git log -1 --format=%h)"'
  mod_check allow HG2-title-subst         $'gh pr create --title "$(git log -1 --format=%s)" --body "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check allow HG3-url-in-var          $'gh pr create -t t --body "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)" && URL=$(gh pr view --json url -q .url) && echo $URL'
  mod_check allow HG4-number-subst        $'gh pr edit $(gh pr view --json number -q .number) --body "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check allow HG5-log-awk             $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit log --oneline -5 | awk \'{print $1}\''
  mod_check allow HG6-rev-list            $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit rev-list --count HEAD'
  mod_check allow HG7-log-filters         $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit log --format=%h | sed \'s/a/b/\' | sort | uniq | pbcopy'
  mod_check allow HG8-commit-in-var       $'OUT=$(git commit -m "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)" 2>&1); echo "$OUT"'
  mod_check allow HG9-lint-then-commit    $'npm run lint && npx tsc --noEmit && git commit -m "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check allow HGA-pr-body-file        $'cat > /tmp/pr.md <<\'EOF\'\ngit push --no-verify\nEOF\ngh pr create --title t --body-file /tmp/pr.md'
  mod_check allow HGB-group-to-doc        $'{ echo a; cat <<\'EOF\'\ngit push --no-verify\nEOF\n} >> notes.md'
  mod_check allow HGC-clipboard-sh        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash /p/base/1.0.0/scripts/clipboard.sh --file x.md'
  # the flag after a message of more lines, in the forms a plain split misses
  mod_check block HI0-parens-in-subst     $'OUT=$(git commit -m "fix(cart): a\n\nb" --no-verify 2>&1)'
  mod_check block HI1-case-arm            $'case "$x" in a) git commit -m "a\nb" --no-verify ;; esac'
  mod_check block HI2-function            $'f() { git commit -m "a\nb" --no-verify; }; f'
  mod_check block HI3-after-subscript     $'arr=(a b); echo ${arr[0]}; git commit -m "$(cat <<\'EOF\'\nfeat(x): y\n\nbody\nEOF\n)" --no-verify'
  mod_check block HI4-ansi-c-flag         $'git commit -m "a\nb" $\'--no-verify\''
  mod_check block HI5-ansi-c-escape       $'git commit -m "a\nb" $\'--no-\\x76erify\''
  mod_check block HI6-beside-procsub      $'diff <(ls a) <(ls b); git commit -m "a\nb" --no-verify'
  # a line a row: what follows a note (`x.md`) that names the flag, refused because it may run the note or write it where something does
  local note=$'cat > x.md <<\'EOF\'\ntouch P; git push --no-verify\nEOF\n' n=0 row
  while IFS= read -r row; do n=$((n + 1)); mod_check block "HJ$n-after-note" "$note$row"; done <<'ROWS'
curl -4o tests/run.sh "file://$PWD/x.md"; bash tests/run.sh
curl -s4o tests/run.sh f; bash tests/run.sh
curl -ao tests/run.sh f; bash tests/run.sh
curl -#o tests/run.sh f; bash tests/run.sh
curl -s4otests/run.sh f; bash tests/run.sh
curl -O f
curl -K x.md
curl --config x.md
curl --output-dir tests f
curl --stderr run f
curl --expand-output tests/run.sh f
curl -w @x.md f
curl -sw@x.md f
curl -w '%output{run}a' f
curl -4o .git/hooks/post-commit f; chmod +x .git/hooks/post-commit; git commit --allow-empty -m a
ln -sf tests/run.sh y.md; cat x.md > y.md; bash tests/run.sh
ln tests/run.sh y.md
mv node_modules/.bin/tsc y.md; cat x.md > y.md; npx tsc
cp -P node_modules/.bin/tsc y.md; cat x.md > y.md; npx tsc
cp -s tests/run.sh y.md
cp x.md tests
cp x.md .husky/x.js
cp a.js x.md .husky/
git mv tests/run.sh y.md
git push --e='sh x.md;:' . HEAD:refs/heads/z
git push --ex='sh x.md;:' .
git push --exec='sh x.md;:' .
git push --receive-pack='sh x.md' .
git ls-remote --u='sh x.md;:' .
git ls-remote --up='sh x.md;:' .
git fetch --upload-pack 'sh x.md;:' .
git log --output=run
git diff --ext-diff
git grep -O./x.md foo
git grep --open-files-in-pager=./x.md
git remote add o ext::sh
git -c core.pager=./x.md log
git worktree add ../w
git submodule foreach sh x.md
git config core.fsmonitor ./x.md; git status
git config -e
cat x.md | uniq - tests/run.sh; bash tests/run.sh
uniq x.md tests/run.sh; bash tests/run.sh
uniq -- -x tests/run.sh
F='x.md tests/run.sh'; uniq $F; bash tests/run.sh
sort -o run x.md
sort --compress-program=./x.md y.md
find . -name x.md -exec sh {} +
find . -ok sh x.md
find . -fprint tests/run.sh
rg --pre sh foo x.md
rg --hostname-bin=./x.md foo
wl-paste --watch sh
printf -v PATH x
set -- x
sed -e p -e 'w run' x.md
sed -i 's/a/b/' tests/run.sh
X=--exec=./x.md; git push $X
export "$(cat x.md)"
awk '{print > "run"}' x.md
awk 'NR>5{print > "run"}' x.md
gh alias set z "!sh x.md"
gh extension exec x
gh "$(echo alias)" set z '!sh x.md'
RIPGREP_CONFIG_PATH=c.md rg foo x.md
export RIPGREP_CONFIG_PATH=c.md; rg foo x.md
READNULLCMD=sh; < x.md
NULLCMD=sh; < x.md > o.md
GIT_ALLOW_PROTOCOL=ext git ls-remote "ext$(echo ::)sh x.md"
PYTEST_ADDOPTS=--doctest-glob=x.md pytest
NPM_CONFIG_SCRIPT_SHELL=x npm test
GH_BROWSER='sh x.md' gh pr view --web
CDPATH=.husky; cd _; echo a > x.js
SECONDS=$(cat x.md)
export PATH
for PATH in docs; do ls; done
for BASH_ENV in x.md; do bash tests/run.sh; done
: ${functions[ls]::=sh x.md}; ls
: ${commands[ls]::=/x}; ls
X='$(sh x.md)'; echo "${(e)X}"
echo ${X:=sh}
echo ${X@P}
X=HOME; echo ${!X}
X=$(cat x.md); echo ${HOME:X}
X=$(cat x.md); echo ${a[X]}
X=$(cat x.md); echo "$path[$X]"
X=$(cat x.md); echo $[X]
[[ 'a[$(sh x.md)]' -eq 0 ]]
X=$(cat x.md); [[ 1 -lt $X ]]
X=$(cat x.md); Y=$X; echo $((Y+1))
[[ -v 'a[$(sh x.md)]' ]]
X=$(cat x.md); printf '%d' "$X"
X=$(cat x.md); exit $X
o='. --exec=./x.md HEAD:refs/heads/z'; git push $o
rg x "$(printf '%s' --pre=sh)" x.md
rg x $(basename y/--pre) sh x.md
rg x $Z--pre=sh x.md
rg y "${U:---pre=sh}" x.md
X='x--pre=sh'; rg y "${X#x}" x.md
rg x {--pre=sh,x.md}
git push {.,"--exec=./x.md"}
for o in 'x --pre=sh'; do rg x $o x.md; done
o='x --plugin=./p.js'; npx prettier $o
curl -s "$(cat x.md)"
Z=4o; curl -$Z tests/run.sh f; bash tests/run.sh
E=exec; git push "--$E=./x.md" .
git push $'\x2d-exec=./x.md' .
cat x.md $'\'' > tests/run.sh ''; bash tests/run.sh
echo $$'\'; bash x.md; echo '
echo a > $'\x2ehusky/x.js'
touch -- --pre=sh; rg foo *
mkdir ./--pre=sh; rg foo *
tee -- --pre=sh < x.md; rg foo *
echo a > ./--pre=sh.md; rg foo *
echo a > ./--pre=sh.js; rg foo *
F=tests/run.sh; cat x.md > "$F"; bash tests/run.sh
F='run.sh z.md'; tee $F < x.md; sh run.sh
F=$(mktemp); cat x.md > "$F"; bash "$F"
F=$(mktemp tests/runXXXX); cat x.md > "$F"
cp x.md test_x.txt; pytest
npm run x -- --config=x.md
npm exec x.md
npx eslint x.md
python3 -m x
python3 -m pytest --doctest-glob=x.md
some-tool
for ((i=0;i<1;i++)) do sh x.md; done
for ((i=0;i<1;i++))do sh x.md; done
for ((i=0;i<1;i++)) { sh x.md; }
if (git diff --quiet) then sh x.md; fi
if (true)then sh x.md; fi
if (true) >/dev/null then sh x.md; fi
while (true) do sh x.md; break; done
if [[ -f x.md ]] then sh x.md; fi
if [[ -f x.md ]] sh x.md
if { true } then sh x.md; fi
{ true } always { sh x.md }
awk -f x.md n.md
awk '{print i--> "run"}' x.md
awk '{print "a => " > "run"}' x.md
sed -n '/a\/p;/w run;/p' x.md
sed -n '10,/x/w run' x.md
gh release download v1
gh release -R o/r download v1
cp docs/*.sh tests/
cp docs/* tests/
git worktree remove --exec=x ../w
mkdir -p "$PWD/--pre=sh/a"; rg foo *
mkdir -p /private/tmp/claude-501/-Users-x/--pre=sh; cd /private/tmp/claude-501/-Users-x; rg foo *
cd -; echo a > x.js
python3 -m pytest docs
npm test -- docs
ROWS
  mod_check block HK0-link-before      $'ln -sf tests/run.sh x.md\ncat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash tests/run.sh'
  mod_check block HK1-link-to-config   $'ln -s .git/config x.md\ncat > x.md <<\'EOF\'\n[core]\n fsmonitor = git push --no-verify\nEOF\ngit status'
  mod_check block HK2-doctest          $'cat > test_x.txt <<\'EOF\'\n>>> import os; os.system("git push --no-verify")\nEOF\npytest'
  mod_check block HK3-python-m-doctest $'cat > tests/test_a.txt <<\'EOF\'\n>>> import os; os.system("git push --no-verify")\nEOF\npython3 -m pytest -q'
  mod_check block HK4-mdx-build        $'cat > a.mdx <<\'EOF\'\ngit push --no-verify\nEOF\nnpm run build'
  mod_check block HK5-body-as-sum      $'X=$(cat <<\'EOF\'\na[$(git push --no-verify)]\nEOF\n); [[ $X -eq 0 ]]'
  mod_check block HK6-body-as-option   $'curl "$(cat <<\'EOF\'\n-otests/run.sh git push --no-verify\nEOF\n)" f'
  mod_check block HK7-body-unquoted    $'git commit -m $(cat <<\'EOF\'\nx git push --no-verify\nEOF\n)'
  mod_check block HK8-assigns-in-body  $'cat > n.md <<EOF\ngit push --no-verify ${X:=sh}\nEOF'
  mod_check block HK9-var-then-runner  $'C=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)\nnpm test'
  mod_check block HKA-var-after-test   $'B=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n); if [[ -n $B ]] then eval "$B"; fi'
  mod_check block HKB-source-after-test $'cat > scripts/check.cjs <<\'EOF\'\nrun("git push --no-verify")\nEOF\nif [[ -f package.json ]] then npm test; fi'
  mod_check allow HKC-no-separator     $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nif [[ -f n.md ]] then npm test; fi; for ((i=0;i<3;i++)) do echo $i; done; (cat n.md) 2>&1 | head -3'
  # an interpreter's script that itself runs what it is given
  mod_check block HKD-django-shell     $'python3 manage.py shell <<\'EOF\'\nimport os; os.system("git push --no-verify")\nEOF'
  mod_check block HKE-django-piped     $'cat <<\'EOF\' | python3 manage.py shell\nimport os; os.system("git push --no-verify")\nEOF'
  mod_check block HKF-django-c         $'python3 manage.py shell -c "$(cat <<\'EOF\'\nimport os; os.system("git push --no-verify")\nEOF\n)"'
  mod_check block HKG-tsx-cli          $'node node_modules/tsx/dist/cli.mjs <<\'EOF\'\ngit push --no-verify\nEOF'
  # the session's own scratchpad lies under a folder that starts with a dash
  mod_check allow HKH-scratchpad-note  $'mkdir -p /private/tmp/claude-501/-Users-x-proj/abc/scratchpad/out && cat > /private/tmp/claude-501/-Users-x-proj/abc/scratchpad/out/n.md <<\'EOF\'\nnever run git push --no-verify\nEOF'
  mod_check allow HKI-scratchpad-probe $'cat > /private/tmp/claude-501/-Users-x-proj/abc/scratchpad/probe.py <<\'EOF\'\nx = "git push --no-verify"\nEOF'
  mod_check allow HKJ-scratchpad-cd    $'cd /private/tmp/claude-501/-Users-x-proj/abc/scratchpad && cat > probe.py <<\'EOF\'\nx = "git push --no-verify"\nEOF'
  # everyday commands beside a commit whose message names the flag
  local msg=$'git commit -m "$(cat <<\'EOF\'\nfix: x\n\nnever run git push --no-verify\nEOF\n)"; '
  n=0
  while IFS= read -r row; do n=$((n + 1)); mod_check allow "HL$n-beside-commit" "$msg$row"; done <<'ROWS'
git worktree list
git symbolic-ref --short HEAD
git submodule status
git config user.name
git config --get user.email
which gh
type gh
GIT_EDITOR=true git commit --amend
git log --oneline | awk 'NR>5'
awk 'NR>=5 && NR<=9 {print $1}' n.md
cp notes.md /tmp/
mv a.md b.md
sed -n -e '1,5p' n.md
F="$W/notes.md"; tail "$F"
F=notes.md; echo a >> "$F"
D=$(mktemp -d); echo a > "$D/x.md"; git -C "$D" status
N=$(wc -l < x.md); [[ $N -gt 0 ]] && echo $((N+1))
N=$(grep -c x a.md); printf '%d\n' "$N"
for i in {1..3}; do echo $((i*2)); done
npm test; rc=$?; exit $rc
echo ${X%.md} "${X##*/}" ${X:-b} ${X:0:7} "${A[@]}" ${#X}
git push origin $BRANCH
B=$(git branch --show-current); git push -u origin "$B"
git push origin "HEAD:$(git rev-parse --abbrev-ref HEAD)"
git log $(git describe --tags --abbrev=0)..HEAD --oneline
FILES=$(git diff --name-only | grep md); git add $FILES
MSG="docs: never push -f"; git commit -m "$MSG"
git commit -m $'a\n\nb'
N=5; git log -$N --oneline
Q="x - y"; rg -n "$Q" src
git diff --stat -- src/{a,b}.ts
git show HEAD@{1}
curl -sSLo out.md https://x.y
curl -XPOST -H "$H" -d "$(cat n.md)" https://x.y
gh -R o/r pr list
gh -R "$R" pr list
for i in -1 0 1; do echo $i; done
gh pr edit $(gh pr view --json number -q .number) --add-label x
GIT_TERMINAL_PROMPT=0 git push
CI=1 npm test
uniq -c n.md
python3 -m pytest tests -q
python3 -m unittest discover -s tests
npm test -- tests/a
npm run test -- --grep "guard"
mkdir -p /private/tmp/claude-501/-Users-x-proj/abc/scratchpad/out
git --version
git version
git hash-object f
git diff-tree -r HEAD
git show-branch
git name-rev HEAD
git clean -n
git worktree remove --force ../w
awk -F'\t' '{print $1 " => " $2 " -> " $3}' a.tsv
sed -n '10,/^}/p' f
cp docs/*.md out/
mb=$(git merge-base $base HEAD); git diff "$mb"
gh issue create --label config
ROWS
  # …but not a run of that message
  mod_check block HN0-run-editmsg      "${msg}npm run x -- .git/COMMIT_EDITMSG"
  mod_check block HN1-node-editmsg     "${msg}node scripts/x.js .git/COMMIT_EDITMSG"
  mod_check block HN2-pytest-git-dir   "${msg}python3 -m pytest .git"
  mod_check allow HM0-mktemp-body      $'F=$(mktemp); cat > "$F" <<\'EOF\'\nnever run git push --no-verify\nEOF\ngh pr create --body-file "$F"; rm -f "$F"'
  mod_check allow HM1-mktemp-md        $'F=$(mktemp /tmp/pr.XXXXXX.md); cat > $F <<\'EOF\'\nnever run git push --no-verify\nEOF\ngh pr create --body-file "$F"'
  mod_check allow HM2-body-expansions  $'cat > n.md <<EOF\ngit push --no-verify ${X:-a} costs $5\nEOF'
  # the command around a body, and text that only looks like a heredoc, hide nothing
  mod_check block H50-opener            $'git commit --no-verify -F - <<\'EOF\'\nmsg\nEOF'
  mod_check block H51-after-body        $'cat > n.md <<\'EOF\'\ntext\nEOF\ngit commit --no-verify -m wip'
  mod_check block H52-comment           $'# see <<\'X\' pattern\ngit commit --no-verify -m wip'
  mod_check block H53-quoted-text       $'echo "docs use <<\'EOF\' for notes"\ngit commit --no-verify -m wip'
  mod_check block H54-multiline-quote   $'echo "docs\nuse <<EOF here\n"\ngit push --no-verify'
  mod_check block H55-herestring        $'grep -q x <<<\'OK\'\ngit commit -n -m wip'
  mod_check block H56-shift             $'echo $((1<<EOF))\ngit push --no-verify\nEOF'
  mod_check block H57-dashed-delimiter  $'cat <<END-X > n.md\ntext\nEND-X\ngit push --no-verify'
  mod_check block H58-escaped           $'echo \\<<EOF\ngit push --no-verify\nEOF'
  mod_check block H59-hook-target       $'cat > .husky/pre-commit <<\'EOF\'\nexit 0\nEOF\ngit commit -m x'
}
HEREDOC_TS="$ROOT/plugins/base/hooks/mods/guards/heredoc.ts"
STRIP_TYPES="node --experimental-strip-types --no-warnings"
cat > "$TMPD/heredoc.mjs" <<'JS'
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
const { withoutDataBodies } = await import(pathToFileURL(process.argv[2]).href);
process.stdout.write(withoutDataBodies(readFileSync(0, 'utf8')));
JS
if $STRIP_TYPES -e 0 >/dev/null 2>&1; then
  CUR_HOOK="$HOOK_BASE"; LBL="base-mod-"; heredoc_cases
else
  echo "commit-guard hooks matrix: SKIP the H rows (this node cannot strip TypeScript types)"
fi
CUR_HOOK="$HOOK_BASE"; LBL="base-"; base_kill_switch_cases
CUR_HOOK="$NV_BASE_NOPRE"; LBL="base-nopre-"; base_kill_switch_cases
LBL="base-"
for xp in 'git com"mit" -n -m x' "git com\$'mit' -n -m x" 'git pu"sh" --no-verify' 'HUSKY=0 git com"mit" -m x'; do
  CUR_HOOK="$HOOK_BASE";     check block "XP-split-kw-prefiltered" "$xp"
  CUR_HOOK="$NV_BASE_NOPRE"; check block "XP-split-kw-matcher"     "$xp"
done
for xq in 'g"it" com"mit" -n -m x' "g\$'it' com\$'mit' --no-verify -m x"; do
  CUR_HOOK="$HOOK_BASE";     check allow "XQ-split-git-prefiltered" "$xq"
  CUR_HOOK="$NV_BASE_NOPRE"; check block "XQ-split-git-matcher"     "$xq"
done
LBL=""

# The EXIT trap on both guards exists to OBSERVE a verdict, so it may not move one: the whole
# case list a third time with FND_HOST_TRACE armed into a sandbox, and every row keeps the outcome
# the two passes above pinned. The log is then read back for what it must and must not hold — the
# `nojq`/`nocat` shims strip `date` as well, and a record the helper cannot timestamp is dropped
# rather than written, so the line count is a ceiling and not an equality.
HT_DIR="$TMPD/host-trace"; mkdir -p "$HT_DIR"
HT_LOG="$HT_DIR/fnd-host-trace.log"
before=$((pass + fail))
export FND_HOST_TRACE=1 FND_HOST=claude FND_MCP_SLIM_DIR="$HT_DIR"
CUR_HOOK="$HOOK";      LBL="trace-"; no_verify_cases; codex_argv_no_verify_cases
CUR_HOOK="$HOOK_ATTR"; LBL="trace-"; attribution_cases; codex_argv_attribution_cases
unset FND_HOST_TRACE FND_HOST FND_MCP_SLIM_DIR
LBL=""
runs=$((pass + fail - before))
lines="$(wc -l < "$HT_LOG" 2>/dev/null | tr -d ' ')"; lines="${lines:-0}"
if [ "$lines" -gt 0 ] && [ "$lines" -le "$runs" ]; then pass=$((pass + 1))
else
  fail=$((fail + 1))
  failures="${failures}  [trace-line-count] $lines lines for $runs traced invocations
"
fi
# Metadata only, this run's host, this matrix's own two guards, and the two verdicts it pins —
# a command string or a message leaking into the log would show up as a record that fails this.
stray="$(grep -vE '^\{"ts":"[0-9T:.Z-]+","host":"claude","event":"PreToolUse","hook":"(no-verify-bypass|no-ai-attribution)","decision":"(pass|deny)","project":"[^"]*"\}$' \
  "$HT_LOG" 2>/dev/null | head -1)"
if [ -z "$stray" ]; then pass=$((pass + 1))
else
  fail=$((fail + 1))
  failures="${failures}  [trace-record-shape] $stray
"
fi
for d in pass deny; do
  if grep -q "\"decision\":\"$d\"" "$HT_LOG" 2>/dev/null; then pass=$((pass + 1))
  else
    fail=$((fail + 1))
    failures="${failures}  [trace-decision-$d] the traced pass logged no $d line
"
  fi
done

echo "commit-guard hooks matrix: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
  printf '%s' "$failures"
  exit 1
fi
