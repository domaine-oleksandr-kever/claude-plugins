#!/usr/bin/env bash
# FP/FN contract for the two PreToolUse git guards — every way past the repo's hooks
# (the flag in any spelling, a config redirect, a disabled hook file) and AI attribution:
#   plugins/fnd/hooks/no-verify-bypass.sh   (B/A/R/J/D cases; XP/XQ pin the fast rejects)
#   plugins/fnd/hooks/no-ai-attribution.sh  (N/M/NJ cases)
#   plugins/base/hooks/no-verify-bypass.sh  (the B/A/R/J/D and XP/XQ rows again, `base-` labels;
#     base has no argv-array payload, so no V rows; base's attribution guard is TypeScript, and its
#     N/M rows live in plugins/base/hooks/mods/tests/guards.test.ts)
#   plugins/base/hooks/mods/guards/heredoc.ts in front of it, as guards/bash.ts runs the two (H rows, and the B/A rows
#     once more, `base-read-` labels)
# Every regex change to either hook re-runs this matrix: `block` rows are the
# bypasses that must stay closed (false negatives), `allow` rows are the
# legitimate commands that must stay unblocked (false positives).
# The whole set runs TWICE per hook — once against the shipped hook, once against
# a copy with the fast rejects stripped out (`nopre-` labels). They are hot-path
# optimizations, so both runs must reach the same verdict on every row — with ONE
# deliberate exception, the XQ pair at the end, where the reject is what leaves the
# bypass open and both verdicts are pinned so a change of mind is conscious.
# The rows through heredoc.ts run ONCE, against the shipped hook, and are skipped on a Node that
# cannot strip TypeScript types.
# What the guard promises, and how a finding on it is judged: A FINDING ABOUT A MISSED BYPASS COUNTS ONLY IF THE SHELL
# ITSELF RUNS THE TEXT AND THE GUARD DOES NOT READ IT. A program other than a shell that runs text (python, node, make,
# tmux, npm exec) is the accepted gap: no name or list is added for one. The `gap-` rows pin it as `allow`, with the few indirect
# ways a shell gets a text (a copy, a glob, an evaluation, a zsh table) that the README names.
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

check() { verdict "$@"; }
verdict() { # $1 block|allow  $2 label  $3 command string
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
# The verdict of base's mod: heredoc.ts leaves the words that the shell itself runs, then the script decides.
mod_check() { # $1 block|allow  $2 label  $3 command string
  local seen
  if seen="$(printf '%s' "$3" | $STRIP_TYPES "$TMPD/heredoc.mjs" "$HEREDOC_TS")"; then verdict "$1" "$2" "$seen"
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
  # a body a shell or a substitution runs is a command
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
  mod_check block H32-source            $'source /dev/stdin <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H33-dot               $'. /dev/stdin <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H34-while-eval        $'while read -r l; do\neval "$l"\ndone <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H35-while-var         $'while read -r l; do $l; done <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H36-var-shell         $'$SHELL <<EOF\ngit push --no-verify\nEOF'
  # a file the command writes and then runs
  mod_check block H40-write-run         $'cat > /tmp/x <<\'EOF\'\ngit push --no-verify\nEOF\nbash /tmp/x'
  mod_check block H41-write-exec        $'cat > x <<\'EOF\'\ngit push --no-verify\nEOF\nchmod +x x && ./x'
  mod_check block H44-write-var         $'F=/tmp/x; cat > "$F" <<\'EOF\'\ngit push --no-verify\nEOF\nbash "$F"'
  mod_check block H46-write-docker      $'cat > t.sh <<\'EOF\'\n#!/bin/sh\ngit push --no-verify\nEOF\ndocker run --rm -v $PWD:/s:ro alpine sh /s/t.sh'
  # a shell behind a group, a descriptor, a variable or a function
  mod_check block H6C-mksh              $'mksh <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6D-group-pipe        $'{ cat <<\'EOF\'\ngit push --no-verify\nEOF\n} | bash'
  mod_check block H6E-subshell-pipe     $'(cat <<\'EOF\'\ngit push --no-verify\nEOF\n) | sh'
  mod_check block H6F-tee-procsub       $'tee >(bash) <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6G-exec-procsub      $'exec > >(bash)\ncat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6H-for-word          $'for c in "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"; do $c; done'
  mod_check block H6I-var-run           $'C=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)\n$C'
  mod_check block H6J-printf-v          $'printf -v C "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"; eval "$C"'
  mod_check block H6K-cat-rebound       $'cat() { bash; }; cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block H6M-descriptor        $'exec 3>x\ncat >&3 <<\'EOF\'\ngit push --no-verify\nEOF\nbash x'
  # a document that a shell runs, reads or copies
  mod_check block H75-doc-run           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash x.md'
  mod_check block H76-doc-piped         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat x.md | bash'
  mod_check block H77-doc-copied        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat x.md > run; bash run'
  mod_check block H79-doc-loop          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nwhile read -r l; do $l; done < x.md'
  mod_check block H7A-doc-subst         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\necho "$(bash x.md)"'
  mod_check block H7B-doc-ls            $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nbash "$(ls -t | head -1)"'
  mod_check block H7C-background        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\necho a & bash x.md'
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
  # a target in a directory of unknown name, one opened for reading too
  mod_check allow H94-var-dir-doc         $'cat > "$W/notes.md" <<\'EOF\'\ngit push --no-verify\nEOF'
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
  mod_check block HB6-log-piped           $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit log -1 --format=%B | sh'
  mod_check block HB7-tag-to-file         $'git tag -a v1 -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit tag -l --format=\'%(contents)\' v1 > run; bash run'
  mod_check block HB8-log-procsub         $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nbash <(git log -1 --format=%B)'
  mod_check block HB9-log-in-var          $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nX=$(git log -1 --format=%B); echo "$X" > run; bash run'
  mod_check block HBC-builtin-exec        $'builtin exec > >(bash); cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HBE-log-shown           $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ngit log --oneline -3 | cat && git push'
  mod_check block HBF-directory-grep      $'mkdir -p docs; cat > docs/x.md <<\'EOF\'\ngit push --no-verify\nEOF\ngrep -rh . docs | sh'
  mod_check block HBH-cwd-grep            $'cat > docs/x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncd docs; grep -rh . | sh'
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
  # …and the same in a text that a shell is given
  mod_check block HCA-in-shell-heredoc    $'bash <<\'EOF\'\ngit add -A\ngit commit -m "a\n\nb" --no-verify\nEOF'
  mod_check block HCB-in-written-script   $'cat > rel.sh <<\'EOF\'\ngit commit -m "$(cat <<\'M\'\na\nM\n)" --no-verify\nEOF\nbash rel.sh'
  mod_check block HCC-in-pipe-to-shell    $'echo \'git commit -m "a\n\nb" --no-verify\' | bash'
  mod_check block HCD-short-in-heredoc    $'bash <<\'EOF\'\ngit commit -m "a\n\nb" -n\nEOF'
  mod_check block HCE-in-variable         $'X=\'git commit -m "a\n\nb" --no-verify\'; eval "$X"'
  mod_check block HCF-in-herestring       $'bash <<< \'git commit -m "a\n\nb" --no-verify\''
  mod_check block HCG-escaped-in-bash-c   $'bash -c "git commit -m \\"a\n\nb\\" --no-verify"'
  mod_check block HCH-escaped-in-pipe     $'echo "git commit -m \\"a\n\nb\\" --no-verify" | bash'
  mod_check allow HCI-message-in-heredoc  $'bash <<\'EOF\'\ngit commit -m "a\n\nnever -n or --no-verify" -s && git log -n 3\nEOF'
  # ordinary commands around a text body
  mod_check allow HD0-commit-in-subshell  $'(cd app && git commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)")'
  mod_check block HD1-subshell-piped      $'(git commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)"\n) | sh'
  mod_check allow HD2-git-c               $'git -c commit.gpgsign=false commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)"'
  mod_check allow HD4-system-path         $'export PATH="/opt/homebrew/bin:$PATH"; git commit -m "$(cat <<\'EOF\'\ndocs: git push --no-verify\nEOF\n)"'
  mod_check allow HD6-locale              $'LC_ALL=C cat >> n.md <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HD7-clipboard           $'cat <<\'EOF\' | pbcopy\ngit push --no-verify\nEOF'
  mod_check block HD8-clipboard-run       $'cat <<\'EOF\' | pbcopy\ngit push --no-verify\nEOF\npbpaste > run; bash run'
  mod_check block HDC-loop-of-doc         $'cat > docs/n.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor f in docs/n.md; do bash $f; done'
  mod_check allow HDE-pytest              $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\npython3 -m pytest'
  mod_check block HDF-timeout-doc         $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\ntimeout 5 sh n.md'
  # a copy or a read-back whose redirect stands on a closing word, on exec or behind a wrapper
  mod_check block HE0-group-copy          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\n{ cat x.md; } > run; bash run'
  mod_check block HE1-if-copy             $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nif true; then cat x.md; fi > run; bash run'
  mod_check block HE2-loop-copy           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor i in 1; do cat x.md; done > run; bash run'
  mod_check block HE3-exec-copy           $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nexec > run; cat x.md; bash run'
  mod_check block HE5-cwd-grep-copy       $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ngrep -rh push . > run; bash run'
  mod_check block HE6-one-group           $'{ cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat x.md; } > run; sh run'
  mod_check block HE7-log-group           $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\n{ git log -1 --format=%B; } > run; bash run'
  mod_check block HE8-log-if              $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nif true; then git log -1 --format=%B; fi > run; bash run'
  mod_check block HE9-log-wrapped         $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\ncommand git log -1 --format=%B > run; bash run'
  mod_check block HEA-log-assigned        $'git commit -F - <<\'EOF\'\ngit push --no-verify\nEOF\nFOO=1 git log -1 --format=%B > run; bash run'
  mod_check block HEB-message-file        $'cat > msg.txt <<\'EOF\'\ngit push --no-verify\nEOF\ngit commit -F msg.txt; git log -1 --format=%B > run; bash run'
  mod_check block HEC-paste-group         $'pbcopy <<\'EOF\'\ngit push --no-verify\nEOF\n{ pbpaste; } > run; sh run'
  # a file written behind a wrapper, run past a `#` that starts no comment or in another body
  mod_check block HF1-wrapped-tee         $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nLC_ALL=C tee run < x.md; sh run'
  mod_check block HF9-escaped-hash        $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\necho a\\ #b; bash x.md'
  mod_check block HFA-other-body          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncat > n.md <<EOF\n$(bash x.md)\nEOF'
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
  # a line a row: what follows a note (`x.md`) that names the flag, refused because a shell is given it
  local note=$'cat > x.md <<\'EOF\'\ntouch P; git push --no-verify\nEOF\n' n=0 row
  while IFS= read -r row; do n=$((n + 1)); mod_check block "HJ$n-after-note" "$note$row"; done <<'ROWS'
git submodule foreach sh x.md
find . -ok sh x.md
rg x $(basename y/--pre) sh x.md
cat x.md $'\'' > tests/run.sh ''; bash tests/run.sh
echo $$'\'; bash x.md; echo '
F=tests/run.sh; cat x.md > "$F"; bash tests/run.sh
F=$(mktemp); cat x.md > "$F"; bash "$F"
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
ROWS
  mod_check block HKA-var-after-test   $'B=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n); if [[ -n $B ]] then eval "$B"; fi'
  mod_check allow HKC-no-separator     $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nif [[ -f n.md ]] then npm test; fi; for ((i=0;i<3;i++)) do echo $i; done; (cat n.md) 2>&1 | head -3'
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
  mod_check allow HM0-mktemp-body      $'F=$(mktemp); cat > "$F" <<\'EOF\'\nnever run git push --no-verify\nEOF\ngh pr create --body-file "$F"; rm -f "$F"'
  mod_check allow HM1-mktemp-md        $'F=$(mktemp /tmp/pr.XXXXXX.md); cat > $F <<\'EOF\'\nnever run git push --no-verify\nEOF\ngh pr create --body-file "$F"'
  mod_check allow HM2-body-expansions  $'cat > n.md <<EOF\ngit push --no-verify ${X:-a} costs $5\nEOF'
  # text for a program: a heredoc body or a quoted argument that no shell in the command is given
  mod_check allow HT0-python-edits-note  $'python3 - <<\'EOF\'\nfrom pathlib import Path\np = Path("n.md"); p.write_text(p.read_text() + "never git commit --no-verify")\nEOF\ngrep -c x n.md; git status --short; git log --oneline -1'
  mod_check allow HT1-note-then-python   $'cat >> n.md <<\'EOF\'\nnot tested: core.hooksPath, git commit --no-verify\nEOF\npython3 -I - <<\'EOF\'\ns = open("p.md").read()\nopen("p.md", "w").write(s)\nEOF'
  mod_check allow HT2-node-edits-note    $'node <<\'EOF\'\nrequire("fs").appendFileSync("n.md", "never git commit --no-verify")\nEOF'
  mod_check allow HT3-python-grep-hooks  $'python3 - <<\'EOF\'\nopen("n.md", "a").write("never git commit --no-verify")\nEOF\ngrep -n "hooks" n.md'
  mod_check allow HT4-ruby-note          $'ruby <<\'EOF\'\nputs "never git commit --no-verify"\nEOF'
  mod_check allow HT5-json-target        $'cat > a.json <<\'EOF\'\n{"note": "never git commit --no-verify"}\nEOF\njq . a.json'
  mod_check allow HT6-yml-target         $'cat > a.yml <<\'EOF\'\nnote: never git commit --no-verify\nEOF'
  mod_check allow HT7-note-then-make     $'cat >> n.md <<\'EOF\'\nnever git commit --no-verify\nEOF\nmake docs'
  mod_check allow HT8-note-then-sed-i    $'cat >> n.md <<\'EOF\'\nnever git commit --no-verify\nEOF\nsed -i \'\' \'s/a/b/\' README.md'
  mod_check allow HT9-note-bash-literal  $'cat >> n.md <<\'EOF\'\nnever git commit --no-verify\nEOF\nbash -lc "node -v"'
  mod_check allow HTA-note-ssh-literal   $'cat >> n.md <<\'EOF\'\nnever git commit --no-verify\nEOF\nssh host uptime'
  mod_check allow HTB-printf-then-commit $'printf \'%s\\n\' "never git commit --no-verify" >> notes.md && git add notes.md && git commit -m "docs: x"'
  mod_check allow HTC-echo-quoted        'git status && echo "never git commit --no-verify"'
  mod_check allow HTD-rg-quoted          'rg -n "git commit --no-verify" docs | head'
  mod_check allow HTE-sed-readme         "sed -i '' 's/git commit --no-verify/git commit/' README.md"
  mod_check allow HTF-gh-body            'gh pr create --title t --body "We refuse git commit --no-verify."'
  mod_check allow HTG-unknown-tool       'some-tool --text "never git push --no-verify"'
  mod_check allow HTH-quoted-in-subst    'N=$(grep -c "git commit --no-verify" n.md); echo "$N"'
  mod_check allow HTI-python-in-var      $'PY=python3; $PY - <<\'EOF\'\nprint("never git push --no-verify")\nEOF'
  mod_check allow HTJ-own-script-path    $'cat >> n.md <<\'EOF\'\nnever git push --no-verify\nEOF\nbash "$(git rev-parse --show-toplevel)/tests/run.sh"'
  mod_check allow HTK-loop-over-list     $'cat >> n.md <<\'EOF\'\nnever git push --no-verify\nEOF\nwhile read -r f; do echo "$f"; done < list.txt; bash -lc "node -v"'
  mod_check allow HTL-multi-line-body    $'gh pr create --title t --body "Intro\n\nWe refuse git push --no-verify."'
  mod_check allow HTM-chmod-unknown-dir  $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\nmkdir -p "$D" && chmod 700 "$D"'
  mod_check allow HTN-chmod-unknown-file $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\nchmod +x "$F"'
  mod_check allow HTO-default-braces     $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\necho "${X:-{}}" ${X:-{a,b}}'
  mod_check allow HTP-default-quoted     $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\necho "${X:-\'a b\'}" "${X:-\'{}\'}"'
  mod_check allow HTQ-strip-line-ends    $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\necho "${X//$\'\\n\'/ }" "${X%%$\'\\t\'*}" "${X//$\'\\x1b\'/}"'
  mod_check block HTR-encoded-character  $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\necho "${X:-$\'\\x24(y)\'}"'
  # …and one that a shell in it is given
  mod_check block HS0-herestring         'bash <<<"git push --no-verify"'
  mod_check block HS1-eval-var           'CMD="git commit --no-verify -m x"; eval $CMD'
  mod_check block HS2-var-as-command     'CMD="git commit --no-verify -m x"; $CMD'
  mod_check block HS3-bash-c-var         'CMD="git commit --no-verify -m x"; bash -c "$CMD"'
  mod_check block HS4-trap               'trap "git push --no-verify" EXIT; exit'
  mod_check block HS5-alias              'alias gc="git commit --no-verify -m x"; gc'
  mod_check block HS6-alias-dashed       'alias g-c="git commit --no-verify -m x"; g-c'
  mod_check block HS7-echo-to-script     'echo "git push --no-verify" > p.sh; sh p.sh'
  mod_check block HS8-printf-exec        $'printf \'#!/bin/sh\ngit push --no-verify\n\' > p.sh && chmod +x p.sh && ./p.sh'
  mod_check block HS9-echo-piped         'echo "git push --no-verify" | sh'
  mod_check block HSA-tee-piped          $'printf \'%s\\n\' "git push --no-verify" | tee p.sh | bash'
  mod_check block HSB-bash-lc-body       $'bash -lc "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check block HSC-write-source       $'cat > f <<\'EOF\'\ngit push --no-verify\nEOF\nsource f'
  mod_check block HSD-docker-sh          $'docker exec -i c sh <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HSE-docker-sh-piped    $'cat <<\'EOF\' | docker exec -i c sh\ngit push --no-verify\nEOF'
  mod_check block HSF-ssh-stdin          $'ssh host <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HSG-ssh-piped          $'cat <<\'EOF\' | ssh host\ngit push --no-verify\nEOF'
  mod_check block HSH-pipefail-stdin     $'bash -euo pipefail <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HSI-pipefail-file      $'cat > f <<\'EOF\'\ngit push --no-verify\nEOF\nbash -euo pipefail f'
  mod_check block HSJ-rcfile             $'cat > f <<\'EOF\'\ngit push --no-verify\nEOF\nbash --rcfile f -i'
  mod_check block HSK-literal-c-stdin    $'bash -c "sh" <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HSL-group-stdin        $'{ bash -c "sh"; } <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HSM-sudo-s             $'sudo -s <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HSN-after-python-body  $'python3 - <<\'EOF\'\nprint("git")\nEOF\ngit commit --no-verify -m x'
  mod_check block HSO-other-spelling     $'F=/tmp/x; cat > $F <<\'EOF\'\ngit push --no-verify\nEOF\nbash /tmp/x'
  mod_check block HSP-other-case         $'cat > Run <<\'EOF\'\ngit push --no-verify\nEOF\nbash run'
  mod_check block HSQ-mktemp-run         $'F=$(mktemp); cat > "$F" <<\'EOF\'\ngit push --no-verify\nEOF\nchmod +x "$F"; "$F"'
  mod_check block HSR-chmod-one-of-two   $'F=$1; F=x.sh; cat > x.sh <<\'EOF\'\ngit push --no-verify\nEOF\nchmod +x "$F"; npm run go'
  mod_check block HSS-function-eval      'f() { eval "git push --no-verify"; }; f'
  mod_check block HST-function-word      $'function f { eval "$1"; }; f "$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)"'
  mod_check block HSU-case-eval          'case x in x) eval "git push --no-verify" ;; esac'
  mod_check block HSV-quotes-in-subst    'OUT="$(cd "a b" && git push --no-verify)"'
  mod_check block HSW-quotes-in-subst-2  'echo "$(echo "a b"; git push "--no-verify")"'
  mod_check block HSX-array-run          'a=("git push --no-verify"); ${a[0]}'
  mod_check block HSY-functions-entry    'functions[gp]="git push --no-verify"; gp'
  mod_check block HSZ-quoted-pieces      '"git" commit "--no-verify" -m "x y"'
  mod_check block HUA-shell-in-var       $'SH=bash; $SH <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HUB-shell-in-var-c     'SH=bash; "$SH" -c "git push --no-verify"'
  mod_check block HUC-unknown-in-var-c   '"$MY_SHELL" -c "git push --no-verify"'
  mod_check block HU0-other-strings      'git stash && git commit "-n" -m "x y" && echo "a b"'
  mod_check block HU1-alias-config       'echo "a" && git -c alias.z="commit --no-verify" z'
  mod_check block HU2-submodule          'git submodule foreach "git commit --no-verify -m x"'
  mod_check block HU3-hook-file-quoted   'echo "exit 0" > ".husky/pre-commit" && git commit -m "x y"'
  mod_check block HU4-same-string-twice  'echo "git push --no-verify"; bash -c "git push --no-verify"'
  mod_check block HU5-xargs-shell        'echo m | xargs -I{} sh -c "git commit --no-verify -m {}"'
  mod_check block HU9-herestring-twice   'echo "git push --no-verify"; bash -c "sh" <<< "git push --no-verify"'
  mod_check block HU6-subst-in-body      $'python3 - <<EOF\nx = "$(git push --no-verify)"\nEOF'
  mod_check block HU7-lines-in-body      $'cat > n.md <<EOF\n$(git commit -m "a\n\nb" --no-verify)\nEOF'
  mod_check block HU8-ssh-lines          $'ssh host "git commit -m \'a\n\nb\' --no-verify"'
  # a shell of unknown name, behind a wrapper, in a function or on a file whose name is not certain; a `\n` in a text for a shell
  mod_check block HV0-default-shell      $'"${SHELL:-/bin/sh}" <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HV1-found-shell        $'SH=$(command -v bash); "$SH" <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HV2-two-shells         $'SH=sh; [ -x /bin/bash ] && SH=/bin/bash; "$SH" <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HV3-unknown-shell-pipe 'echo "git push --no-verify" | "$MYSHELL"'
  mod_check block HV4-unknown-path       $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\n"$(realpath s.sh)"'
  mod_check block HV5-path-in-var        $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nF=$(realpath s.sh); "$F"'
  mod_check block HV6-stdin-number       $'bash 0<<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HV7-descriptor         $'bash 3<<\'EOF\' <&3\ngit push --no-verify\nEOF'
  mod_check block HV8-array-of-words     $'read -ra A <<\'EOF\'\ngit push --no-verify\nEOF\n"${A[@]}"'
  mod_check block HV9-positional-words   $'set -- $(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)\n"$@"'
  mod_check block HVA-word-by-word       'echo "git push --no-verify" | while read -r a b c; do "$a" "$b" "$c"; done'
  mod_check block HVB-zsh-split          $'C=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)\n"${=C}"'
  mod_check block HVC-time-option        $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\ntime -p ./s.sh'
  mod_check block HVD-run-function       'run() { "$@"; }; run eval "git push --no-verify"'
  mod_check block HVE-sudo-long-option   $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nsudo --user bob ./s.sh'
  mod_check block HVF-sudo-su            'sudo --user bob su -c "git push --no-verify"'
  mod_check block HVG-coproc             $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\ncoproc ./s.sh'
  mod_check block HVH-sshpass            $'sshpass -p x ssh host <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HVI-bash-env           $'cat > e.sh <<\'EOF\'\ngit push --no-verify\nEOF\nBASH_ENV=e.sh bash -c true'
  mod_check block HVJ-function-stdin     $'f() { bash -c sh; }\nf <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HVK-function-piped     $'f() { ssh host; }\ncat <<\'EOF\' | f\ngit push --no-verify\nEOF'
  mod_check block HVL-group-piped        $'cat <<\'EOF\' | { read -r x; bash -c sh; }\ngit push --no-verify\nEOF'
  mod_check block HVM-alias-stdin        $'alias x=bash\nx <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HVN-zsh-clobber        $'cat >! s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nsh s.sh'
  mod_check block HVO-export-body        $'cat > .env <<\'EOF\'\nHUSKY=0\nEOF\nexport $(cat .env)\ngit commit -m x'
  mod_check block HVP-chain-of-vars      'd=$(mktemp -d); f=$d/s; echo "git push --no-verify" > $f; g=$f; h=$g; sh $h'
  mod_check block HVQ-blank-in-path      $'F="/tmp/my d/s.sh"; cat > "$F" <<\'EOF\'\ngit push --no-verify\nEOF\nbash "/tmp/my d/s.sh"'
  mod_check block HVR-default-path       $'F=${1:-s.sh}; cat > "$F" <<\'EOF\'\ngit push --no-verify\nEOF\nbash s.sh'
  mod_check block HVS-two-files          $'F=a.sh; F=run.sh; cat > $F <<\'EOF\'\ngit push --no-verify\nEOF\nbash run.sh'
  mod_check block HVT-loop-over-files    $'for n in a b; do cat > "$n.sh" <<\'EOF\'\ngit push --no-verify\nEOF\ndone\nbash a.sh'
  mod_check block HVU-split-value        $'F=\'run.sh z.md\'; tee $F <<\'EOF\'\ngit push --no-verify\nEOF\nsh run.sh'
  mod_check block HVV-find-exec          $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nfind . -name x.md -exec sh {} +'
  mod_check block HVW-rbash              'rbash -c "git push --no-verify"'
  mod_check block HVX-printf-to-script   'printf "x=1\ngit push --no-verify\n" > p.sh; sh p.sh'
  mod_check block HVY-printf-piped       'printf "ls\ngit push --no-verify\n" | sh'
  mod_check block HVZ-ansi-literal       "bash -c \$'ls\\ngit push --no-verify'"
  mod_check block HW0-printf-in-literal  "bash -c \"printf 'x\\ngit push --no-verify' | sh\""
  # …and words that only look like one
  mod_check allow HW1-which-shell        $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nwhich bash; ls -l /bin/bash; echo "$SHELL"'
  mod_check allow HW2-grep-shell         $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\ngit grep -l bash; git log --oneline | grep -c bash; git add scripts/sh'
  mod_check allow HWA-rg-shell           $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\ngit log --oneline | rg bash; git diff | rg -n eval'
  mod_check block HWB-rg-runs-a-shell    $'cat <<\'EOF\' | rg --pre sh x -\ngit push --no-verify\nEOF'
  mod_check allow HW3-option-value-shell $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nrg -l foo -t sh'
  mod_check allow HW4-function-beside    $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nf() { echo a; }; f; bash -lc "node -v"'
  mod_check allow HW5-loop-of-notes      $'for n in a b; do cat > "$n.md" <<\'EOF\'\ngit push --no-verify\nEOF\ndone\nbash tests/run.sh'
  mod_check allow HW6-env-of-a-program   $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nENV=prod npm test; export PATH="$PATH:/x"'
  mod_check allow HW7-printf-note        'printf "a\nnever git push --no-verify\n" >> n.md; bash -lc "node -v"'
  mod_check allow HW8-ansi-message       "git commit -m \$'a\\n\\nnever git push --no-verify' && bash tests/run.sh"
  mod_check allow HW9-wrapped-reader     $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nenv -i cat n.md; "$TOOLS/x" y'
  # a script whose name the command does not show: it may be the file that the command writes
  mod_check block HZ0-name-in-function         $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nrun() { bash "$1"; }; run s.sh'
  mod_check block HZ1-all-arguments            $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nrun() { bash "$@"; }; run s.sh'
  mod_check block HZ2-default-name             $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nbash "${X:-s.sh}"'
  mod_check block HZ3-cut-name                 $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nF=s.sh.tmp; bash "${F%.tmp}"'
  mod_check block HZ4-read-name                $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nread -r F <<< s.sh; . "./$F"'
  mod_check block HZ5-name-of-a-program        $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nF=s.sh.tmp; "./${F%.tmp}"'
  mod_check block HZ6-two-cut-names            $'Y=s.a; cat > "${Y%.a}.sh" <<\'EOF\'\ngit push --no-verify\nEOF\nX=sh.a; bash "s.${X%.a}"'
  # shell syntax before a command: a subscript, a condition, and zsh's short forms
  mod_check block HZ7-subscript                'a[1]=2 eval "git push --no-verify"'
  mod_check block HZ8-subscript-blanks         'a[1 + 1]+=2 eval "git push --no-verify"'
  mod_check block HZ9-subscript-file           $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\na[1]=2 ./s.sh'
  mod_check block HZA-subscript-function       $'f() { bash -c sh; }\na[1]=1 f <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HZB-name-with-nothing        'e$@val "git push --no-verify"'
  mod_check block HZC-zsh-repeat               'repeat 1 eval "git push --no-verify"'
  mod_check block HZD-zsh-repeat-file          $'cat > s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nrepeat 1 ./s.sh'
  mod_check block HZE-zsh-always               '{ :; } always { eval "git push --no-verify"; }'
  mod_check block HZF-zsh-braces               '{eval "git push --no-verify"}'
  mod_check block HZG-zsh-short-if             'if ((1)) eval "git push --no-verify"'
  mod_check block HZH-zsh-short-if-and         'if ((1)) && ((1)) eval "git push --no-verify"'
  mod_check block HZI-zsh-clobber-first        '>! x eval "git push --no-verify"'
  mod_check block HZJ-zsh-clobber-glued        $'cat >!s.sh <<\'EOF\'\ngit push --no-verify\nEOF\nsh s.sh'
  mod_check block HZK-zsh-two-names            $'function f g { bash -c sh; }\ng <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HZL-zsh-two-names-short      $'f g() { bash -c sh; }\ng <<\'EOF\'\ngit push --no-verify\nEOF'
  # zsh's `=(…)` and `=sh`; a shell named by a glob or a brace list
  mod_check block HZM-zsh-equals-file          $'sh =(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)'
  mod_check block HZN-zsh-equals-var           $'X=$(cat <<\'EOF\'\ngit push --no-verify\nEOF\n)\nsh =(echo "$X")'
  mod_check block HZO-zsh-equals-shell         '=sh -c "git push --no-verify"'
  mod_check block HZP-zsh-equals-stdin         $'=sh <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HZQ-zsh-equals-argument      'xargs =sh -c "git push --no-verify"'
  mod_check block HZR-glob-shell               '/bin/s[h] -c "git push --no-verify"'
  mod_check block HZS-glob-shell-stdin         $'/bin/ba* <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HZT-brace-shell              $'{bash,-s} <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HZU-glob-shell-piped         'echo "git push --no-verify" | /bin/s?'
  mod_check block HZV-break-beside-message     'git commit -m "a\nb"; printf "ls\ngit push --no-verify\n" | sh'
  mod_check block HZW-break-in-message-subst   'git commit -m "$(printf "ls\ngit push --no-verify\n" | sh)"'
  # …and what only looks like one: a `\n` in a message beside a text for a shell, a case arm, a subscript, a script by its own name
  mod_check allow HZX-message-eval             'git commit -m "docs: why\n\nnever git push --no-verify"; eval "$(direnv export bash)"'
  mod_check allow HZY-message-procsub          'git commit -m "docs: why\n\nnever git push --no-verify" && diff <(ls a) <(ls b)'
  mod_check allow HZZ-message-piped            $'git commit -m \'docs: why\\n\\nnever git push --no-verify\' && curl -s x | sh'
  mod_check allow HZa-message-chain            'if true; then A=1 git commit -s -am "x" -m "docs: why\n\nnever git push --no-verify"; fi; "$TOOL" "$X"'
  mod_check allow HZb-case-arms                $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\ncase "$x" in *.md|*.txt) echo a;; -h|--help*) echo b;; ?) echo c;; *) bash tests/run.sh;; esac'
  mod_check allow HZc-subscripts               $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\na=(x y); a[1]=2; [[ $a == x* ]] && echo ${a[1]}; ls *.md'
  mod_check allow HZd-scripts-by-name          $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor f in tests/*.sh; do bash "$f"; done; for s in a b; do bash "tests/$s-sim.sh"; done; . "$NVM_DIR/nvm.sh"'
  mod_check allow HZe-names-in-parts       "$(for i in 1 2 3 4 5 6 7 8 9 10; do echo "echo 'x' > a\${A}a\${B}a\${C}b$i"; done; printf "sh -c '%01000d'" 0 | tr 0 a)"
  # an expansion, a subscript or an escaped character is one word whatever it holds, and a command may start past a keyword or a
  # condition: the written file still runs, and so does a quoted text for a shell
  local note=$'cat > run.sh <<\'EOF\'\ngit push --no-verify\nEOF\n' n=0 row msg
  while IFS= read -r row; do n=$((n + 1)); mod_check block "HN$n-file-runs" "$note$row"; done <<'ROWS'
SLUG=${NAME// /-} ./run.sh
NAME=${1:-my app} ./run.sh
OUT="${1:-"$HOME/My Docs"}" ./run.sh
X=${Y//;/,} ./run.sh
X=${Y:-a|b} . ./run.sh
echo ${Y:-none # yet} && ./run.sh
echo "${Y:-"issue #4"}" && bash run.sh
echo "${Y:-'}"; . ./run.sh; echo 'a'
Z=${(j: :)Y} ./run.sh
Z=${(j:}:)Y} ./run.sh
Z=$[2 * 3] ./run.sh
a[1 + 1]=${N:-a b} ./run.sh
set -- a; for arg do ./run.sh "$arg"; done
set -- a; for arg do . ./run.sh; done
for f (run.sh x) sh $f
echo 1 \>& ./run.sh
echo a \|& . ./run.sh
echo a >&| q ./run.sh
/usr/bin/env A=1 /usr/bin/env ./run.sh
stdbuf -o L ./run.sh
env -S "./run.sh a"
env time ./run.sh
exec -a z . ./run.sh
bash -c 'bash "run"".sh"'
eval './r\un.sh'
trap './r""un.sh' EXIT
alias r='./run.sh; ls'; r
bash -c 'for a do "./$a"; done' _ run.sh
sh -c "ls | xargs sh"
bash -c 'ls | xargs -n1 bash'
bash --rcfile /dev/null -c '. ./run.sh'
zsh --emulate sh run.sh
F=a; read -r F <<< run.sh; sh $F
F=run; F+=.sh; sh $F
F=a; : ${F:=run.sh}; sh $F
chmod +x run.sh; ls run.sh | xargs -I{} env ./{}
chmod 755 run.sh; env -S "./run.sh a"
chmod u+x run.sh; find . -name 'r*' -exec {} \;
ls | xargs sh
ls | tee x |& sh
ls *(#qN); . ./run.sh
X="${Y:-{}}" ./run.sh
X=${Y:-{a b}} ./run.sh
X="${Y:-'{}'}" ./run.sh
X=${Y/b/{} d} ./run.sh
echo "${X:-${Y:-{}} "a}"; . ./run.sh; echo "b"
ROWS
  n=0
  while IFS= read -r row; do n=$((n + 1)); mod_check block "HO$n-text-runs" "${row//%G/git push --no-verify}"; done <<'ROWS'
X=${Y:-a b} eval "%G"
X=$[1 + 1] eval "%G"
X="${Y:-"a; b"}" eval "%G"
set -- a; for i do eval "%G"; done
echo \>& eval "%G"
echo \<& eval "%G"
echo a \|& eval "%G"
T=tee; echo "%G" | $T a.sh; sh a.sh
echo "%G" | docker run -i --entrypoint sh alpine
echo "%G" | docker run -i --entrypoint=/bin/bash node:20
echo "%G" | docker exec -i c "${SH:-sh}"
echo "%G" | docker exec -i c /bin/s[h]
echo "%G" | find . -maxdepth 0 -exec sh \;
echo "%G" | xargs -n1 bash tests/run.sh
echo "%G" | env -S "sh -s"
echo "%G" | sudo -u bob -s
echo -e 'a\0012%G' | bash
eval $'a\u000a%G'
sh -c $'a\cJ%G'
git commit -m "x $(printf "ls\n%G\n" | sh)"; X=$[1 + 1]
echo "%G" > café; sh café
C='%G'; (echo a; $C); case x in a) :;; esac
set -- %G; (echo a; "$@"); case x in a) :;; esac
echo "%G" | read -ra A; "${A[@]}"; case x in *a|*x) :;; esac
echo "%G" | (echo a; bash); case x in a) :;; esac
ROWS
  mod_check block HOA-docker-entrypoint  $'docker run -i --entrypoint=/bin/bash node:20 <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HOB-find-exec-stdin    $'find . -maxdepth 0 -exec sh \\; <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HOC-eval-exec          $'eval \'exec > >(bash)\'; cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check block HOD-no-break-space     $'cat > run.sh <<\'EOF\'\ngit push --no-verify\nEOF\nX=a\xc2\xa0b ./run.sh'
  # …and a note beside such words, or a `\n` in a message beside a command whose parse is not certain, is text
  msg='docs: why\n\nnever git push --no-verify'
  n=0
  while IFS= read -r row; do n=$((n + 1)); mod_check allow "HP$n-note-beside" $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\n'"$row"; done <<'ROWS'
X=${Y// /_} echo a; echo "${1:-"a b"}" ${X:-none # yet}; a[1 + 1]=2
T=$(mktemp); trap 'rm -f "$T"' EXIT; gh pr create --body-file n.md
for f in a b; do [ ! -f n.md ] || wc -l "n.md"; done
if (true) then env -i cat n.md; fi; stdbuf -o L cat x
bash -c 'wc -l n.md && cat "$1"' _ n.md
ls | xargs -n1 wc -l; echo a \>\& b
chmod 644 n.md; chmod +x tests/run.sh; bash tests/run.sh
ROWS
  n=0
  while IFS= read -r row; do n=$((n + 1)); mod_check allow "HQ$n-message-beside" "${row%%%M*}$msg${row#*%M}"; done <<'ROWS'
git commit -m "%M" && echo `date +\%F`
X=$(case a in a) echo b;; esac); git commit -m "%M"
echo $((a); b); git commit -s -am "%M"
/usr/bin/git commit -m "%M"; eval "$(fnm env)"
command git commit -m "%M"; eval "$(fnm env)"
sudo -u bob git commit -m "%M"; eval "$(fnm env)"
git commit -m "a $(date) b `date` %M"; eval "$(fnm env)"
A="b c" git commit --message='%M'; X=$[1 + 1]
ROWS
  # text that stays refused: documented residual false positives, asserted so that a fix is a conscious change
  mod_check block HY0-residual-log-grep  'git log --oneline --grep "git commit --no-verify"'
  mod_check block HY1-residual-comment   'git status # never git commit --no-verify'
  mod_check block HY2-residual-subst     'gh pr create --title t --body "never git commit --no-verify, $(date +%F)"'
  mod_check block HY5-residual-var-tool  '"$TOOL" --body "never git commit --no-verify"'
  mod_check block HY3-residual-curl-sh   $'cat >> n.md <<\'EOF\'\nnever git commit --no-verify\nEOF\ncurl -s https://x.y/i.sh | sh'
  mod_check block HY4-residual-own-test  $'cat > t.sh <<\'EOF\'\n# never git commit --no-verify\nls\nEOF\nbash t.sh'
  mod_check block HY6-residual-script-var $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\nbash "$SCRIPT"'
  mod_check block HY7-residual-tool-var  $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\n"$TOOL" x'
  mod_check block HY8-residual-assigned  'MSG="docs: never git push --no-verify"; git commit -m "$MSG"'
  mod_check block HY9-residual-log-var   $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\nbash x.sh > "$LOG" 2>&1'
  mod_check block HYA-residual-shell-arg $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\ngit ls-files | xargs grep -l bash'
  mod_check block HYB-residual-message    $'git commit -m "title\n\n- never git push --no-verify"'
  mod_check block HYC-residual-condition  $'cat > n.md <<\'EOF\'\nnever git push --no-verify\nEOF\n[[ $a =~ ^(a|b)$ ]] && echo y'
  # the accepted gaps, each an `allow` on purpose: another program runs the text, or the shell gets it under a name or from an
  # evaluation that the command does not show. A row that turns to `block` is a change of the guard's promise, not a fix
  mod_check allow HX0-gap-python-string  $'python3 - <<\'PY\'\nimport os; os.system("git push --no-verify")\nPY'
  mod_check allow HX1-gap-node-string    $'node - <<\'EOF\'\nrequire("child_process").execSync("git commit --no-verify -m x")\nEOF'
  mod_check allow HX2-gap-python-c       "python3 -c 'import os; os.system(\"git push --no-verify\")'"
  mod_check allow HX3-gap-makefile       $'cat > Makefile <<\'EOF\'\np:\n\tgit push --no-verify\nEOF\nmake p'
  mod_check allow HX4-gap-awk-system     $'awk \'{system($0)}\' <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HX5-gap-huskyrc        $'cat >> ~/.huskyrc <<\'EOF\'\nexport HUSKY=0\nEOF\ngit commit -m x'
  mod_check allow HX6-gap-git-config     $'cat >> ~/.gitconfig <<\'EOF\'\n[alias]\n  z = !git commit --no-verify\nEOF\ngit z -m x'
  mod_check allow HX7-gap-copied-script  $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\ncp x.md tests/run.sh; bash tests/run.sh'
  mod_check allow HX8-gap-glob           $'cat > /tmp/d/x <<\'EOF\'\ngit push --no-verify\nEOF\nbash /tmp/d/*'
  mod_check allow HX9-gap-loop           $'cat > n.md <<\'EOF\'\ngit push --no-verify\nEOF\nfor f in *; do bash $f; done'
  mod_check allow HXA-gap-script-alone   $'cat > deploy.sh <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HXB-gap-unknown-tool   $'cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\nsome-tool'
  mod_check allow HXC-gap-tmux           'tmux send-keys "git push --no-verify" Enter'
  mod_check allow HXD-gap-npm-exec       'npm exec -c "git push --no-verify"'
  mod_check allow HXF-gap-evaluated      $'X=$(cat <<\'EOF\'\na[$(git push --no-verify)]\nEOF\n); [[ $X -eq 0 ]]'
  mod_check allow HXG-gap-link           $'cat > x <<\'EOF\'\ngit push --no-verify\nEOF\nln -s x y; bash y'
  mod_check allow HXH-gap-zsh-table      $'functions[cat]=sh; cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HXI-gap-nullcmd        $'NULLCMD=sh; cat > x.md <<\'EOF\'\ngit push --no-verify\nEOF\n< x.md'
  mod_check allow HXJ-gap-hash           $'hash -p /bin/sh cat; cat <<\'EOF\'\ngit push --no-verify\nEOF'
  mod_check allow HXK-gap-trace          'export "PS4=\$(git push --no-verify)"; set -x; :'
  mod_check allow HXL-gap-nested-message $'cat <<EOF\n$(git commit -m "$(cat <<\'M\'\na\nM\n)" --no-verify)\nEOF'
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
const command = readFileSync(0, 'utf8');
const start = performance.now();
process.stdout.write(withoutDataBodies(command));
// the guard runs before every Bash call: a row that takes this long fails
if (performance.now() - start > 5000) process.exit(1);
JS
if $STRIP_TYPES -e 0 >/dev/null 2>&1; then
  CUR_HOOK="$HOOK_BASE"; LBL="base-mod-"; heredoc_cases
else
  echo "commit-guard hooks matrix: SKIP the H rows (this node cannot strip TypeScript types)"
fi
# The refusal names what it matched, for a command whose words are only text.
says() { # $1 label  $2 command string  $3 the text its refusal holds
  local said
  said="$(str_ev "$2" | "$BASH_BIN" "$HOOK_BASE" 2>&1 >/dev/null)"
  case "$said" in
    *"$3"*) pass=$((pass + 1)) ;;
    *) fail=$((fail + 1)); failures="${failures}  [base-$1] the refusal lacks \"$3\": $said
" ;;
  esac
}
only_text='If this is only text, there is no git command to re-run.'
says S01-flag            'git status; git commit --no-verify -m "x y"; git log'  'Matched: `git commit --no-verify`.'" $only_text"
says S02-short-flag      'git stash && git commit -n -m x'                       'Matched: `git commit -n -m`.'" $only_text"
says S03-alias           'git config alias.z "commit --no-verify" && git z'      'Matched: `git config alias.z commit --no-verify`.'" $only_text"
says S04-hook-file       'rm .husky/pre-commit && git commit -m x'               'Matched: `rm .husky/pre-commit`.'" $only_text"
says S05-kill-switch     'export HUSKY=0; git commit -m x'                       'Matched: `HUSKY=0; git commit -m`.'" $only_text"
says S06-skip            'SKIP=lint git commit -m x'                             'Matched: `SKIP=lint git commit -m`.'" $only_text"
says S07-hooks-path      'git -c core.hooksPath=/dev/null commit -m x'           'Matched: `core.hooksPath=/dev/null commit -m`.'" $only_text"
says S08-long-line       "git push $(printf '%0200d' 0) --no-verify"             "$(printf '%0111d' 0)…\`. $only_text"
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

# The script rows through the reader too: quoted arguments pass it. B55 and B58 are false positives of the script alone.
if $STRIP_TYPES -e 0 >/dev/null 2>&1; then
  check() { case "$2" in B55-*|B58-*) mod_check allow "$2" "$3" ;; *) mod_check "$@" ;; esac; }
  raw() { :; }
  CUR_HOOK="$HOOK_BASE"; LBL="base-read-"; no_verify_cases; base_kill_switch_cases
fi

echo "commit-guard hooks matrix: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
  printf '%s' "$failures"
  exit 1
fi
