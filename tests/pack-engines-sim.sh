#!/usr/bin/env bash
# The npm package `slim-engines` (plugins/slim/scripts/engines, CONTRACT.md §9).
# Part A, always: scripts/pack-engines.cjs against a fake `npm` first on PATH — argv, output, exit codes.
# Part B, containers: pack, install with no network, `npm ci --ignore-scripts` from its lockfile, the same
# output as the repository and the same text as on this host, the media backend without and with ffmpeg,
# the types, and the plugin folder on its own. It prints SKIP with the reason when docker, an image or a
# mount is missing. REQUIRE_CONTAINERS=1 makes a SKIP red (the Linux jobs of CI set it); without it an
# environment failure is never a red row.
# The repository is mounted read-only and every check runs with --network none. Only two steps use the
# network: the pull of node:22-slim and the build of the check image (ffmpeg, typescript).
# Exit 0 = green or skipped.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACK="$ROOT/scripts/pack-engines.cjs"
ENGINES="$ROOT/plugins/slim/scripts/engines"
CASES="$ROOT/tests/fixtures/slim-engines-package"
PLAIN=node:22-slim
RECIPE='FROM node:22-slim
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg && rm -rf /var/lib/apt/lists/*
RUN npm install -g --no-audit --no-fund typescript@5.9 @types/node@22'
# The tag carries the recipe's checksum, so an edited recipe is never run with an image built from the old one.
CHECK="slim-engines-check:$(printf '%s' "$RECIPE" | cksum | cut -d ' ' -f 1)"
NODE_BIN="$(command -v node)"
VERSION="$("$NODE_BIN" -p 'require(process.argv[1]).version' "$ENGINES/package.json")"
TGZ="slim-engines-$VERSION.tgz"

TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0; failures=""
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); failures="${failures}  [$1] $2
"; }
finish() {
  echo "pack-engines-sim: $pass passed, $fail failed"
  [ "$fail" -eq 0 ] && exit 0
  printf '%s' "$failures"
  exit 1
}

# skip <rows> <reason> — ends the suite: these rows cannot run here
skip() {
  echo "pack-engines-sim: $1 SKIP ($2)"
  [ "${REQUIRE_CONTAINERS:-}" != 1 ] || bad "$1" "SKIP with REQUIRE_CONTAINERS=1: $2"
  finish
}
need_docker() {
  command -v docker >/dev/null 2>&1 || skip containers "no docker on PATH"
  docker info >/dev/null 2>&1 || skip containers "docker does not answer"
  docker image inspect "$PLAIN" >/dev/null 2>&1 || docker pull -q "$PLAIN" >/dev/null 2>&1 || skip containers "no $PLAIN image"
}

integrity_of() { "$NODE_BIN" -e 'process.stdout.write("sha512-" + require("crypto").createHash("sha512").update(require("fs").readFileSync(process.argv[1])).digest("base64"))' "$1"; }

# ------------------------------------------------------------- A. the pack script, fake npm --
mkdir -p "$TMP/bin" "$TMP/nodeonly"
ln -s "$NODE_BIN" "$TMP/bin/node"
ln -s "$NODE_BIN" "$TMP/nodeonly/node"
cat > "$TMP/bin/npm" <<'FAKE'
#!/bin/sh
printf '%s\n' "$@" > "$FAKE_LOG"
case "$FAKE_MODE" in
  fail) echo "npm error fake failure" >&2; exit 1 ;;
  silent) exit 0 ;;
esac
while [ $# -gt 0 ]; do
  if [ "$1" = --pack-destination ]; then printf 'fake archive' > "$2/$FAKE_TGZ"; fi
  shift
done
FAKE
chmod +x "$TMP/bin/npm"

O="$TMP/out.txt"; E="$TMP/err.txt"; RC=0
# pack <mode> [args...] — the script with the fake npm
pack() {
  local mode="$1"; shift
  RC=0
  rm -f "$TMP/argv"
  PATH="$TMP/bin:/usr/bin:/bin" FAKE_LOG="$TMP/argv" FAKE_MODE="$mode" FAKE_TGZ="$TGZ" node "$PACK" "$@" >"$O" 2>"$E" || RC=$?
}

pack good --out "$TMP/a/new"
if [ "$RC" -eq 0 ]; then ok; else bad A-exit "exit $RC: $(cat "$E")"; fi
want="archive=$TMP/a/new/$TGZ
integrity=$(integrity_of "$TMP/a/new/$TGZ")"
if [ "$(cat "$O")" = "$want" ]; then ok; else bad A-stdout "got: $(cat "$O")"; fi
want="pack
$ENGINES
--pack-destination
$TMP/a/new"
if [ "$(cat "$TMP/argv")" = "$want" ]; then ok; else bad A-argv "npm got: $(tr '\n' ' ' < "$TMP/argv")"; fi

printf 'released' > "$TMP/a/new/$TGZ"
pack good --out "$TMP/a/new"
if [ "$RC" -eq 2 ] && [ ! -e "$TMP/argv" ] && [ "$(cat "$TMP/a/new/$TGZ")" = released ]; then ok
else bad A-exists "exit $RC, npm started: $([ -e "$TMP/argv" ] && echo yes || echo no)"; fi

pack good --out "$TMP/a/new/$TGZ/x"
if [ "$RC" -eq 2 ] && [ ! -e "$TMP/argv" ] && grep -q 'cannot create' "$E" && [ ! -s "$O" ]; then ok; else bad A-out-below-a-file "exit $RC: $(cat "$E")"; fi

pack good
if [ "$RC" -eq 1 ] && [ ! -e "$TMP/argv" ]; then ok; else bad A-no-out "exit $RC"; fi
pack good --out
if [ "$RC" -eq 1 ] && [ ! -e "$TMP/argv" ]; then ok; else bad A-out-empty "exit $RC"; fi
pack good --out "$TMP/a/x" --publish
if [ "$RC" -eq 1 ] && [ ! -e "$TMP/argv" ]; then ok; else bad A-extra-argument "exit $RC"; fi

pack fail --out "$TMP/a/fail"
if [ "$RC" -eq 2 ] && grep -q 'fake failure' "$E" && [ ! -s "$O" ]; then ok; else bad A-npm-fails "exit $RC: $(cat "$E")"; fi
pack silent --out "$TMP/a/silent"
if [ "$RC" -eq 2 ] && [ ! -s "$O" ]; then ok; else bad A-npm-writes-nothing "exit $RC"; fi
RC=0; PATH="$TMP/nodeonly" node "$PACK" --out "$TMP/a/none" >"$O" 2>"$E" || RC=$?
if [ "$RC" -eq 2 ] && grep -q 'did not start' "$E" && [ ! -s "$O" ]; then ok; else bad A-npm-missing "exit $RC: $(cat "$E")"; fi

# <REQUIRE_CONTAINERS>:<exit code> with no docker on PATH
for want in :0 1:1; do
  RC=0; (PATH="$TMP/nodeonly"; REQUIRE_CONTAINERS="${want%:*}"; fail=0; need_docker) >"$O" 2>&1 || RC=$?
  if [ "$RC" -eq "${want#*:}" ] && grep -q 'containers SKIP (no docker on PATH)' "$O"; then ok; else bad "A-no-docker-$want" "exit $RC: $(cat "$O")"; fi
done

# ------------------------------------------------------------------------------ B. containers --
need_docker

WORK="$TMP/work"
mkdir -p "$WORK"
# run <image> <command...> — no network, this user, the repository read-only, the work folder at /w
run() { docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$ROOT:/repo:ro" -v "$WORK:/w" -w /w "$@"; }
run "$PLAIN" sh -c 'test -f /repo/scripts/pack-engines.cjs && echo up > /w/probe' >/dev/null 2>&1
[ -f "$WORK/probe" ] || skip containers "docker cannot mount $ROOT or $TMP"

# line <name> <pattern> <text> — one printed line per container check, red unless <text> matches
line() {
  echo "pack-engines-sim: $1: $3"
  if printf '%s\n' "$3" | grep -Eq -- "$2"; then ok; else bad "$1" "want /$2/, got: $3"; fi
}
tail1() { tail -n 1; }

# B1 — the archive holds the engines folder's files, no more and no fewer
packed="$(run "$PLAIN" node /repo/scripts/pack-engines.cjs --out /w/out 2>&1)"
printed="$(printf '%s\n' "$packed" | sed -n 's/^integrity=//p')"
if [ ! -f "$WORK/out/$TGZ" ]; then bad B1-pack "$packed"; finish; fi
echo "pack-engines-sim: B1-pack: $(printf '%s' "$packed" | tr '\n' ' ')"
if [ "$printed" = "$(integrity_of "$WORK/out/$TGZ")" ]; then ok; else bad B1-integrity "$packed"; fi
inside="$(tar -tzf "$WORK/out/$TGZ" | sed 's|^package/||' | LC_ALL=C sort)"
folder="$(cd "$ENGINES" && git ls-files -co --exclude-standard | LC_ALL=C sort)"
echo "pack-engines-sim: B1-files: $(printf '%s\n' "$inside" | wc -l | tr -d ' ') files: $(printf '%s' "$inside" | tr '\n' ' ')"
if [ "$inside" = "$folder" ]; then ok; else bad B1-files "archive and folder differ: $(printf '%s\n%s\n' "$inside" "$folder" | LC_ALL=C sort | uniq -u | tr '\n' ' ')"; fi

# B2 — install in an empty project, no network
mkdir -p "$WORK/app"
printf '{"private":true}\n' > "$WORK/app/package.json"
installed="$(run -w /w/app "$PLAIN" npm install --offline --no-audit --no-fund "/w/out/$TGZ" 2>&1)"
line B2-install 'added 1 package' "$(printf '%s' "$installed" | tr '\n' ' ')"
locked="$("$NODE_BIN" -p 'require(process.argv[1]).packages["node_modules/slim-engines"].integrity' "$WORK/app/package-lock.json" 2>/dev/null)"
if [ -n "$locked" ] && [ "$locked" = "$printed" ]; then ok; else bad B2-lock "lock file: $locked, printed: $printed"; fi

cp "$CASES/check.mts" "$CASES/types.mts" "$CASES/types-commonjs.cts" "$WORK/app/"
# example <marker> <file> — one code block of CONTRACT.md, as a reader copies it
example() { awk -v m="<!-- example:$1 -->" '$0 == m { f = 1; next } f == 1 && /^```/ { f = 2; next } f == 2 && /^```/ { exit } f == 2' "$ENGINES/CONTRACT.md" > "$WORK/app/$2"; }
example package example.mts
example package-media example-media.mts
app() { run -w /w/app "$@" 2>&1; }

# B2 — a clean copy of the project, installed from its lockfile as a caller's build does
mkdir "$WORK/ci"
cp "$WORK/app/package.json" "$WORK/app/package-lock.json" "$WORK/app/example.mts" "$WORK/ci/"
line B2-ci 'added 1 package.* compressed [0-9.]+ [0-9]+ $' "$(run -w /w/ci "$PLAIN" sh -c 'npm ci --ignore-scripts --offline --no-audit --no-fund && node example.mts /repo/tests/fixtures/app.log' 2>&1 | tr '\n' ' ')"

# B3 — named imports, and the repository's own result
results="$(app "$PLAIN" node check.mts compress)"
for name in jira adf log gradients; do
  line "B3-$name" "^$name .*decision=compressed .*same-hash=true same-text-twice=true\$" "$(printf '%s\n' "$results" | grep "^$name ")"
done
# host_text <fixture> — the sha256 of the text this host's Node makes, by the same call as check.mts
host_text() { "$NODE_BIN" -e '
  const { compress } = require(process.argv[1]);
  const { text } = compress({ data: require("fs").readFileSync(process.argv[2], "utf8") }, { maxMs: 0 });
  console.log(require("crypto").createHash("sha256").update(text).digest("hex"));
' "$ENGINES/index.cjs" "$ROOT/tests/fixtures/$1"; }
host="$("$NODE_BIN" -p '[process.platform, process.arch, process.version].join(" ")')"
for pair in jira:jira-issue-ELC-104.json log:app.log gradients:slim-engines-package/gradients.json; do
  name="${pair%%:*}"
  here="$(host_text "${pair#*:}")"
  there="$(printf '%s\n' "$results" | sed -n "s/^$name .* text=\([0-9a-f]*\) .*/\1/p")"
  echo "pack-engines-sim: B3-host-$name: $host $here, container $there"
  if [ -n "$here" ] && [ "$here" = "$there" ]; then ok; else bad "B3-host-$name" "host text $here, container text $there"; fi
done
entries="$(app "$PLAIN" node check.mts entries)"
line B3-entries '^main v1 .*media kind=gif target=x\.1568\.jpg .*jq 1 spans same=true .*media-backend js' "$(printf '%s' "$entries" | tr '\n' ' ')"
line B3-codecs-closed 'ERR_PACKAGE_PATH_NOT_EXPORTED' "$(app "$PLAIN" node -e 'require("slim-engines/codec/png.cjs")' | grep -o 'ERR_PACKAGE_PATH_NOT_EXPORTED' | head -n 1)"

# B4 — the media entry with no program on PATH
app "$PLAIN" node check.mts png big.png >/dev/null
line B4-png '^compressed kind=image format=png backend=js outputs=1 jpeg=true .* fits=true' "$(app "$PLAIN" node check.mts media /w/app/big.png /w/app/big.1568.jpg | tail1)"
{ printf '\0\0\0\040ftypisom'; head -c 1000 /dev/zero; } > "$WORK/app/stub.mp4"
line B4-mp4 '^refused reason=no-backend figure="media: no backend \(install ffmpeg\)" install-message=true written=false' "$(app "$PLAIN" node check.mts media /w/app/stub.mp4 /w/app/stub.frames/001.jpg | tail1)"
if [ -e "$WORK/app/stub.frames" ]; then bad B4-no-folder "a refused video left stub.frames"; else ok; fi

rm -f "$WORK/app/big.1568.jpg"
line B4-forced '^refused reason=no-backend .* install-message=true written=false' "$(app -e SLIM_MEDIA_BACKEND=ffmpeg "$PLAIN" node check.mts media /w/app/big.png /w/app/big.1568.jpg | tail1)"

# B6 — the plugin folder alone, as an installed plugin is: no npm step, no repository around it
cp -R "$ROOT/plugins/slim" "$WORK/slim"
"$NODE_BIN" -e '
  const fs = require("fs"); const w = process.argv[2];
  const text = fs.readFileSync(process.argv[1], "utf8");
  fs.writeFileSync(w + "/distill.json", JSON.stringify({ v: 1, text, cwd: "/w", session_id: "s" }));
  fs.writeFileSync(w + "/view.json", JSON.stringify({ v: 1, path: "/w/app/big.png", allowed_out: "/w/app/big.1568.jpg", cwd: "/w/app", session_id: "s" }));
' "$ROOT/tests/fixtures/app.log" "$WORK"
alone() { docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$WORK:/w" -w /w "$PLAIN" sh -c "$1" 2>&1; }
# summary — the answer's fields a check reads, from the core's one JSON line
summary() { "$NODE_BIN" -e 'const s = require("fs").readFileSync(0, "utf8"); try { const r = JSON.parse(s); console.log(`decision=${r.decision} engine=${r.engine} bytes=${r.bytesIn}->${r.bytesOut}`); } catch (_) { console.log(`not JSON: ${s.slice(0, 300)}`); }'; }
line B6-distill '^decision=compressed engine=log' "$(alone 'node slim/scripts/slim.cjs --distill < distill.json' | summary)"
line B6-view '^decision=compressed engine=media' "$(alone 'node slim/scripts/slim.cjs --view < view.json' | summary)"
if [ -s "$WORK/app/big.1568.jpg" ]; then ok; else bad B6-view-file "--view wrote no big.1568.jpg"; fi
rm -f "$WORK/app/big.1568.jpg"

# B7 — the two examples of CONTRACT.md §9
cp "$ROOT/tests/fixtures/jira-issue-ELC-104.json" "$WORK/app/ticket.json"
line B7-example '^compressed [0-9.]+ [0-9]+$' "$(app "$PLAIN" node example.mts ticket.json | tail1)"
line B7-example-media '^compressed view big\.png: ' "$(app "$PLAIN" node example-media.mts big.png | head -n 1)"
rm -f "$WORK/app/big.1568.jpg"

# ------------------------------------------------- the check image: ffmpeg and typescript --
if ! docker image inspect "$CHECK" >/dev/null 2>&1; then
  if ! printf '%s\n' "$RECIPE" | docker build -t "$CHECK" - >"$TMP/build.log" 2>&1; then
    skip "ffmpeg and type rows" "the image $CHECK did not build: $(tail -n 1 "$TMP/build.log")"
  fi
fi

# B5 — the media entry with ffmpeg
line B5-png '^compressed kind=image format=png backend=ffmpeg outputs=1 jpeg=true .* fits=true' "$(app "$CHECK" node check.mts media /w/app/big.png /w/app/big.1568.jpg | tail1)"
app "$CHECK" ffmpeg -loglevel error -y -f lavfi -i testsrc=size=1280x720:rate=10:duration=12 -pix_fmt yuv420p rec.mp4
line B5-mp4 '^compressed kind=video format=mp4 backend=ffmpeg outputs=6 jpeg=true ' "$(app "$CHECK" node check.mts media /w/app/rec.mp4 /w/app/rec.frames/001.jpg | tail1)"
# <format> <extension> <frames>; the gif is animated
for picture in 'jpeg jpg 1' 'webp webp 1' 'gif gif 5'; do
  set -- $picture
  app "$CHECK" ffmpeg -loglevel error -y -f lavfi -i testsrc=size=2400x1600:rate=5 -frames:v "$3" "$1-in.$2"
  line "B5-$1" "^compressed kind=image format=$1 backend=ffmpeg outputs=1 jpeg=true size=1568x1045 " "$(app "$CHECK" node check.mts media "/w/app/$1-in.$2" "/w/app/$1-in.1568.jpg" | tail1)"
done
for recording in 'mov libx264' 'webm libvpx'; do
  set -- $recording
  app "$CHECK" ffmpeg -loglevel error -y -f lavfi -i testsrc=size=1280x720:rate=10:duration=5 -c:v "$2" -pix_fmt yuv420p "$1-in.$1"
  line "B5-$1" "^compressed kind=video format=$1 backend=ffmpeg outputs=3 jpeg=true size=1280x720 " "$(app "$CHECK" node check.mts media "/w/app/$1-in.$1" "/w/app/$1-in.frames/001.jpg" | tail1)"
done

# B7 — the types, with the module settings of a Node 22 program
typed="$(app "$CHECK" sh -c 'ln -s "$(npm root -g)/@types" node_modules/@types && tsc --version && tsc --strict --noEmit --module nodenext --target es2023 check.mts types.mts example.mts example-media.mts && echo types ok')"
line B7-types 'types ok$' "$(printf '%s' "$typed" | tr '\n' ' ')"
for module in commonjs nodenext; do
  typed="$(app "$CHECK" sh -c "tsc --strict --noEmit --module $module --target es2023 types-commonjs.cts && echo types ok")"
  line "B7-types-require-$module" '^types ok ?$' "$(printf '%s' "$typed" | tr '\n' ' ')"
done

finish
