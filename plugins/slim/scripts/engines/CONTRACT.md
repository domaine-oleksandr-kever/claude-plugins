# slim engines — library contract v1

`plugins/slim/scripts/engines/` is a compression library any Node program can embed: a microservice,
a CLI, a hook on another harness. It takes one payload, decides what kind of data it is, compresses it
with the algorithm for that kind, and returns the result as data. It never reads the environment,
never touches the filesystem or the network, never starts a timer and never logs. Whatever has to be
kept — the original, the rows a crush dropped — comes back in the result for the **caller** to store.
One file is different: `media-backend.cjs` (§5a) runs programs and writes files, and no other engine
file requires it. The folder is also the npm package `slim-engines` (§9).

```js
import { compress, sniff, peek } from './engines/index.cjs';   // or: const { compress } = require(…)
```

Dependency-free: Node built-ins only, and of those only `crypto` (content hashes) and `zlib` (the
PNG codec). Every engine file requires nothing but `crypto`, `zlib` and its siblings. Only
`media-backend.cjs` also requires `fs`, `path` and `child_process`, so a program that does not import
it never loads them: `index.cjs`, `media.cjs`, `jq.cjs` and `spans.cjs` read no file and start no process.
The types are in the `.d.cts` file beside each of these five files.

## 1. Input

One call: `compress(input, options)`.

`input`

| field | type | meaning |
|---|---|---|
| `data` | `string \| Buffer \| object` | the payload. A Buffer is checked for binary magic bytes, then decoded as UTF-8. An object is serialized with `JSON.stringify` (a circular one is refused). Only a Buffer carries bytes: a plain `Uint8Array` is serialized as an object. |
| `hint` | `{ mime?, filename?, source?, variables?, focus? }` | optional. Detection is content-based and never reads it. An engine may read documented fields: **figma-nodes** reads `variables` (the Figma `/v1/variables/local` payload, an object) and `filename` (a `<key>-<node>.nodes.json` name gives the file key); **text** reads `focus` (a question about the text, see **text**). A hint that is not a plain object is ignored. |

`options` (all optional)

| option | default | meaning |
|---|---|---|
| `budgetBytes` | `null` | byte budget of the plain-text window (`null` → 12288). When set, html output is clipped to it too (body windowed first, links and scripts kept). |
| `maxMs` | `5000` | wall-clock budget. `0` = none; a negative value = already expired (the deterministic way to test the budget path). Every engine checks it before it starts; json and log also between stages, html every 512 tokens, and figma discards a pass that ends late. Past it the input comes back as `passthrough` / `budget-exceeded`. A single regex or stage already running is not interrupted, so the overrun is bounded by that unit, not by `maxMs`. |
| `engines` | `null` | allow-list of engine ids (`null` → all). A payload sniffed as another engine comes back `passthrough` / `engine-not-allowed`. |
| `engine` | `null` | run this engine and skip detection (the caller already knows the kind). |
| `profile` | `'default'` | the only profile in v1. Anything else → `refused` / `bad-option`. |
| `plainBytes` | `65536` | plain text at or under this size is never windowed (`passthrough` / `plain-gate`). |
| `spillDir` | `''` | prefix of the paths the text cites for parts (`<<full=<spillDir>/<name> …>>`). Empty → the bare name. |
| `spillNames` | `{ original: 'slim-original-', rows: 'slim-rows-', ids: 'slim-ids-' }` | name prefix per spill kind. |
| `trace` | `false` | fill `stats.stages` with the pipeline stages that changed bytes. |
| `targetBytes` | `null` | json / jsonl, figma-nodes, a11y, lint, listing, csv and xml: the size the caller can show. A JSON body still above it after the crush runs the `trim` and `fit` stages (see **json**); a node tree above it folds its deepest levels (see **figma-nodes**); a snapshot folds harder (see **a11y**); lint output keeps fewer locations per group (see **lint**); a listing lowers its fold threshold (see **listing**); a table profile drops its rows, then samples (see **csv**); an element tree drops samples, then folds its deepest level (see **xml**). Other engines ignore it. |
| `maxInputBytes` | `67108864` | larger input → `refused` / `too-large`. |
| `marker` | `'handle'` | `'ccr'` reproduces Headroom's content-hash crush marker; parity tests only. |

An option of the wrong type is `refused` / `bad-option`, with the field named in `warnings`. So is an
option passed as an explicit `undefined` (`spillNames` apart): leave it out instead.

## 2. Detection

`sniff(input)` → `{ engine, confidence, reason }`, where `engine` is one of `json | jsonl | log | html
| figma | figma-nodes | adf | text | a11y | lint | listing | csv | xml | binary | none` and `confidence` is 0..1. Content only; first match wins:

1. **binary** — a Buffer starting with PNG, JPEG, GIF8, `%PDF-`, zip (`PK\x03\x04`), gzip (`1F 8B`),
   `RIFF…WEBP`, wasm (`\0asm`), ELF or Mach-O magic, or holding a NUL byte in its first 8192 bytes; a
   string holding a NUL there, or starting with `%PDF-` or `\u0089PNG`.
2. **none** — empty or whitespace only.
3. **json / adf / figma-nodes** — the text (BOM stripped) opens with `{` or `[` and `JSON.parse` accepts it;
   a bare `{type:'doc', content:[…]}` Atlassian document is `adf`; a Figma REST nodes response — an
   object whose non-empty `nodes` map holds, for every id, a `document` with a string `type`, at least
   one of them with `absoluteBoundingBox` or `children` — is `figma-nodes` (confidence 0.95, reason
   `figma-rest-nodes`). Anything else, including a `nodes` map with a null or document-less entry, is `json`.
   `sniff()` answers `json` / `object` for every object passed as `data`, an Atlassian document too;
   `compress()` serializes it first, so the same object runs the `adf` engine.
4. **figma** — Figma design-context JSX: `data-node-id="`, `className="` and `var(--` each at least 3 times.
5. **guards → text** — text no transforming engine may touch, checked in the first 64 KB:
   `diff` (two or more `diff --git` / `--- a/` / `+++ b/` / `@@ -n,n +n,n @@` lines), `test-output`
   (jest `PASS`/`FAIL` heads and `Tests:` totals, TAP `ok n`, `N passing/passed/failed`, pytest `===
   … passed … ===`, go `--- PASS`/`ok  pkg 0.4s`, rspec `N examples, N failures`, three or more ✓/✗
   lines), `template` (`{%`, `{{`, `<%`, `<?php`), `code` (a `#!` shebang), `markup` (an HTML
   fragment: a leading HTML element such as `<div>` or `<section>`, no `<?xml` prolog, no HTML page).
6. **xml** — `<?xml`, or a leading element that is neither HTML nor an HTML page (`<head`/`<body`
   in the first 2048 chars); never a root `<html>` (XHTML, prolog or not, is html); reason `svg` when
   the root element is `<svg`, else `xml`.
7. **a11y** — a browser accessibility snapshot, checked in the first 64 KB: at least 20 tree lines and
   80 % of the lines that are not blank, a fence or a `#` heading; reason `playwright` (`- role "name"
   [attr] [ref=eN]` lines, refs on 30 % of them) or `devtools` (`uid=… role` lines). Ahead of the fence
   rule, because an action result carries its snapshot beside a code fence.
8. **fence** — one dominant markdown fence (≥ 80 % of the bytes, ≤ 3 preamble and trailer lines): the
   body's engine, reason `fence`.
9. **jsonl** — two or more lines, every non-blank line a JSON object or array.
10. **csv** — a delimited table in the first 64 KB: for `,`, tab or `;`, at least 20 records (quoted
    fields may hold the delimiter, `""` and line breaks; text after a closing quote rules the delimiter
    out) of which ≥ 95 % have the header's width, that width ≥ 3; the header has no number cell, does not
    open with a date (`T` form too), time or level (so a comma-shaped log stays a log), and no cell parses
    as the type its column's values share. The widest such delimiter wins; reason `csv`.
11. **listing** — 50 or more non-blank lines that are a path list (reason `listing-flat`: 90 % or more
    bare paths without whitespace, URLs and `-` lines excluded, half of them holding a `/` or an
    extension that starts with a letter, half of those with a `/` sharing their top directory with
    another line, and fewer than half holding `,` `;` `=` or ending in `:<digits>`, so CSV rows,
    decimals, versions, base64 and `grep -c` counts are not paths), `ls -R` blocks (`listing-ls-R`: a
    `dir:` header, entries without a `/`) or `tree` box drawing (`listing-tree`: 90 % of the lines
    after the root under `├──`/`└──`/`|--`). After csv, so a table is never read as paths; ahead of the
    code rule, because a path such as `export/feed.csv` opens like code.
12. **code → text** — non-markup text where 30 % of the first 200 non-empty lines open like code
    (`import`, `const`, `function`, `def`, `return`, `{`, `}`, `//`, …). After the fence, JSONL, csv
    and listing rules, because a JSON line opens with a brace too and a path may open like code.
13. **html** — opens with `<!doctype html` or `<html`, or has `<head`/`<body` in the first 2048 chars.
14. **lint** — linter output: 30 or more non-blank lines, ≥ 70 % of them in a linter grammar (ESLint
    stylish / unix, stylelint, theme-check `[level] file:line`, tsc `file(l,c): error TSn:` or
    `file:l:c - error TSn:`, `prettier --check` `[warn] file`, their summary lines and quoted source
    excerpts), ≥ 25 % of them problems; confidence 0.9 with a summary line, else 0.8. A
    `file:line: text` line counts only when it names a level, so grep hits are not lint.
15. **log** — the log detector's confidence ≥ 0.5 (level fields such as `ERROR`/`[warn]`/`error:`).
16. **text** — reason `prose`.

`peek(text)` → `{ format, hint }`: a one-line shape hint (`array of N`, the top-level keys, or a
whitespace-collapsed head preview) for a caller that shows a stub instead of a payload.

## 3. Engines

**json** — the shape-driven JSON pipeline, in order: ADF documents → markdown; noise drop (`null`,
`{}`, `[]`, avatar/thumbnail keys, Atlassian `self` REST links); opaque long strings (data URIs, base64,
URLs over 160 chars) clipped to 64 chars plus their length; then the crush of uniform arrays (a port of
Headroom's SmartCrusher): an array of 5+ same-shape objects keeps about 15 position anchors spread
over its front, middle and back, plus every error row, structural outlier, numeric anomaly and change
point (so more than 15 rows can stay, and the first row is not guaranteed), and the dropped rows leave as
a `rows` part cited by `{"_ccr_dropped":"<<full=<path> N_rows_offloaded>>"}`; number and string arrays
are sampled with a `…N more of M omitted` element. With `targetBytes` set and the crushed body still
above it, two more stages run on its row arrays (arrays of objects): `trim` cuts the long prose
strings in the rows of every row array (over 340 chars, holding whitespace, not under an
`id`/`key`-named field) to their first 300 chars plus `… [+N chars]`, longest first across arrays,
until the body fits; `fit`, if it still does not, keeps an evenly spaced subset of the largest row
array's rows (first and last included) and moves the rest, as
their untrimmed originals, to another `rows` part cited the same way. Each leaves a warning (`trim: N
long strings cut to 300 chars`, `fit: N of M rows offloaded to meet targetBytes`), and a body that
still misses the target says so (`targetBytes T not met: B B`). Keys, numbers and short strings are
never touched; `spill` is the untouched input as always. It also unwraps a dominant markdown fence and a pure
MCP text-block envelope and slims what is inside; the prose around a fence counts against `targetBytes`. Never touches: error envelopes (`isError`, non-empty
`errors`/`userErrors`, `error`) — `passthrough` / `error-shape`; numbers `JSON.parse` cannot round-trip
— `passthrough` / `number-precision`. A result that is not smaller is `passthrough` / `no-gain`.

**jsonl** — the same pipeline over the rows of a JSON-lines stream, crushed as the array they are.

**log** — signal selection for log and build output (a port of Headroom's LogCompressor): keeps error
and fail lines with their context, stack traces (up to 3 traces of 20 lines; runtime frames collapse
first), summary lines, a few warnings; repeated warnings are deduplicated with a ` ×N` count; a
trailer counts the lines omitted per level (`M other` for DEBUG and level-less lines). It selects
lines, it never samples or rewrites one. Logs under 50 lines pass through, and so does a log with no
line to keep (all DEBUG or INFO), reason `no-signal`.

**html** — a page reduced to what a reader takes from it: `# <title>`, one `meta:` line
(`description`, `og:title`, `canonical`), the visible body text with h1–h6 as `#…`, list items as `- `
/ `1. `, `pre` fenced, inline `code` in backticks and table rows joined with ` | `; then `links (N):`
(`- <text> → <href>`, deduped by href, first text wins, at most 200 then `- … N more`) and `scripts (N):`
(every `<script src>` in page order). Dropped: script, style, svg, noscript, template, iframe and canvas
contents, comments, and the text of nav, footer, aside and aria-hidden subtrees (their links are still
listed). Entities are decoded. Malformed markup degrades to text.

**figma** — lossless compaction of Figma dev-mode design-context JSX: repeated `className` values move
to a `C17:` legend (repeated `var(--…)` tokens inside it to `$N`), `data-node-id` values become `#n17`
with the map leaving as an `ids` part (`ids=<path>` in the header), and identical sibling subtrees fold
to one exemplar plus a line listing what differed. The output starts with `<<slim-jsx>>` (a wire
format other plugins match).

**figma-nodes** — a Figma REST `GET /v1/files/:key/nodes` response as a markdown build tree, one line
per visible node: `[TYPE] "name" #id WxH @x,y`, then the TEXT content (in full), a `T<n>` type style
from a document-wide table, and the attributes (auto-layout, sizing, fills, strokes, radius, effects,
grids, constraints when not TOP/LEFT, named styles, component props).
Measurements round to 0.5 px. Dropped: vector geometry, `absoluteRenderBounds`, `exportSettings`,
thumbnails, the instance `overrides` array, and `visible:false` subtrees (counted). Adjacent siblings
identical apart from id, position, image ref and text fold into one exemplar with a `×N` mark and a
`folds ×N` block listing, per folded sibling, every id and what differed — so every visible node id and
every text value stays in the output. With `targetBytes` set and the tree above it, the deepest level
folds first, one level per pass, until the text fits: each node at the new last level keeps its line
plus `… N nodes deeper folded` under it, the `nodes:` header adds `· N below depth D folded to fit`,
the stage is `depth` and the warning `depth: N nodes below depth D folded to meet targetBytes`; the
ids and texts below depth D are then only in the original, and two siblings at depth D fold into one
exemplar only when what they folded is identical too, apart from ids and absolute position. It
never folds past the root's direct children; a tree that does not fit even then comes back whole.
With `hint.variables` a bound value reads `$Collection/Name (<node value>)` and the header says
`tokens: variables`; without it bindings read `$var:<short id>`. A variable whose modes resolve to
≥ 2 distinct values adds `; modes Desktop 20 · Mobile 15` inside the parentheses (first 4 modes, then
`· +N more`; an alias into another collection resolves in that collection's default mode; an
unresolvable or cyclic mode is left out) — never `/`, so `pad a/b/c/d` and `[size]/lh` keep their
separators. A dominant markdown fence around the response is unwrapped, its preamble and trailer
kept. The result carries `meta: { nodes, hidden,
folded }`; `figureLine(bytesIn, bytesOut, meta)` exported by `figma-nodes.cjs` prints
`figma-nodes: <in> B → <out> B (-NN.N%) nodes=N hidden=N folded=N`. The original's spill name ends
`.json`.

**csv** — a delimited table as a profile. Header `<<slim-csv>> <rows> rows × <cols> cols · delimiter
<, | tab | ;> · <size> · <n> rows shown` (plus `· N rows of another width` when ragged). `columns:`,
one line per column: name, type (`number`, `integer`, `date` for ISO dates, `bool`, `category` when
distinct/non-null < 0.5 and ≤ 50 distinct, `string`, `empty`), `min`/`max` as written (number, integer,
date), `nulls` (empty, `null`, `n/a`, `nan`), `distinct`, then a bool's or category's values with
` ×count` (most frequent first) or `e.g.` three distinct samples. In this column block a value without
whitespace (a handle, SKU, URL, id) is never clipped up to 400 chars, then cut to 400 plus `…`; any other
value is clipped like a table cell. A
number column reads `1,299.00` or, in a `;` file first, `1.299,00`. Then a markdown table: a `#`
column with the data-row number, the header, rows 1–3 and three sampled rows in file order, cells
as written with `|` → `\|`, line breaks → `<br>`, a cell over 160 chars cut to 120 plus `… [+N chars]`.
Samples and sampled rows come from a PRNG seeded with the content hash. A footer names the next call:
`lookup({ path, question })` on the original (the `full=` handle, the view's `original:` line or the
viewed file). With `targetBytes`, stages `rows`
(6 → 3 → 0 table rows) then `samples` (3 → 1), each with a warning; a profile that still misses says
`targetBytes T not met: B B`. A dominant markdown fence is unwrapped, its preamble and trailer
kept. Forced on text that is no table: `passthrough` / `non-csv`.

**adf** — a bare Atlassian document converted to markdown (media render as `_(media omitted)_`).

**lint** — linter output parsed to `{ file, line, col, level, rule, message }` and grouped by level,
rule and message template (quoted strings → `'…'`, digits → `N`, `/a/b/` → `/PATH/`): errors, then
warnings, then notes (info, suggestion, style), larger groups first. Output: a header
`<<slim-lint>> <grammars> · N problems: E errors, W warnings, N notes · F files · R rules · K
locations shown, first k per group`; per group `rule (E 12) — <message or template>`, its first 5
locations verbatim (`file:line:col`, tsc `file(line,col)`, the message beside each when the group's
messages differ, a tsc record's indented elaboration lines under it), then `… +N in M files (file
×n, …)` naming every file; up to 10 other lines verbatim; the tool's own summary lines verbatim,
`rules: R · files: F` and the next call. Records are matched before summary lines, and ties order
by code unit, never by locale. With `targetBytes` set and the text above it, each fold names its
first 8 files then `+N more` (stage `files-8`), then the locations per group drop to 3 (`locs-3`),
then 1 (`locs-1`), then none (`counts`); a text still above it comes back for the caller to stub. Not lint →
`passthrough` / `non-lint`; not smaller → `no-gain`. The original's spill name ends `.txt`.

**listing** — a path list as a directory outline. The paths (one per line, `ls -R` blocks joined to
their header, `tree` lines joined to their parents, a `tree -f` full path taken as it is) build a trie printed top-down in input order (an `ls -t` keeps its newest first): one
line per directory holding files, or empty, `<dir>/ (N files, M dirs)`, then its files by bare name,
two spaces in, while it holds at most 8; a bigger one carries on its own line an extension histogram
(top 8, then `other N`) and up to 3 example names, the first ones of the input, one per top extension first
(`./assets/ (1,350 files): .js 610, .css 380 · e.g. a.js, b.css, c.svg`). Bare relative paths at the
top print under `(top level)`. An order across directories is kept within each directory only. Depth is never cut. With `targetBytes` the threshold falls 8 → 4 → 0,
stages `listing`, `fold4`, `fold0`; at 0 every directory folds without example names; a text still
over it comes back for the caller to stub. The header `<<slim-listing>> <flat|ls-R|tree> · N paths · N
files in N dirs · N files folded in N dirs · shown N lines` is followed by the input lines that are
not paths, verbatim; the last line names the next call (a narrower `find`/`ls`, or a windowed Read of
the original). Names are printed as they came or counted, never rewritten. Nothing folded and no
`targetBytes` the input exceeds → `no-gain`; text that is not a listing → `non-listing`.

**xml** — an XML document as an element tree, one line per element (`name attr="v"…: text`, nesting
by indent; a wrapper with one child element chains on with ` › `). Five or more same-name siblings
fold into `name ×N {fields}` — `@attr`, child names in first-seen order, `+` for a child repeated
inside a record, `#text` — followed by three records as compact markup in document order (first,
middle, last; `#N` = the record's 1-based position among those siblings; CDATA keeps its wrapper);
a shape is the set of attribute and child names, order aside; siblings of several shapes list each
shape `{fields} ×n`, most frequent first (at most 12, then `… N more shapes` and one `fields:` line
with every field and its record count), with its own samples. Folded siblings carrying an
`id`/`xml:id` list every id in input order on an `ids:` line (a run of consecutive numbered ids as
`P0…P1999`); a sibling with an id that has no child element or nests further ids (a Figma node)
never folds. A text value and an attribute value over 200 chars become their first 60 chars and
`… (N chars)` (an `http(s)` URL under 2,048 chars is kept), except a multi-line text body of an
element outside a fold; an element with text beside child elements is written inline in document
order, whole, its children never folded; a sample stops at 1,500 chars. An SVG (root `<svg`) keeps
its markup one element per line — attributes, ids, `<use>` refs, `<text>`, `style`/`fill`/`stroke`/
`class` and `<style>` whole — with `d`/`points` over 40 chars as `d="(N chars)"`, drops comments,
`<metadata>` and the `inkscape:`/`sodipodi:`/`sketch:`/`serif:` elements and attributes, and folds
five or more adjacent leaves without an id whose attributes are equal but for elided geometry into
one line with `×N`. The first
line is `<<slim-xml>> xml <root> · N elements · B B · …` (or `svg · …` with the viewBox and what was
elided), the last names `lookup({ path, question })`. With `targetBytes`: samples 3 → 1 → 0 (stage
`samples`), then the deepest level folds into its parent's line (`… N elements deeper folded`, stage
`depth`), down to the root's children; a text that still misses says `targetBytes T not met: B B`.
A dominant markdown fence is unwrapped (the header leads, the prose follows). Passthroughs carry
`format: 'xml' | 'svg'`. The original's spill name ends `.txt`.

**text** — the plain-text window, the only thing slim ever does to code, diffs, test output or prose:
at or under `plainBytes` nothing happens; above it the head keeps whole lines up to a third of
`budgetBytes`, the tail fills the rest, and one marker line in between says
`[slim: <hidden> of <total> lines hidden (<bytes> B)]`. Fewer than 3 lines, a first/last line that
overflows its share, or whole lines that fill less than half of `budgetBytes`, falls back to a
character window with `[slim: <bytes> B hidden]`. With `hint.focus`, its words of four characters
or more (question words such as `what`, `page`, `list` left out; at most 24) are matched in each line,
lowercased, as substrings; a word on more than a quarter of the lines does not count. The run of whole
lines of at most half of `budgetBytes` holding the most matches (from its first matching line) is kept
when the head and tail would hide any of it: then a head of up to a sixth of `budgetBytes`, the run,
and a tail in what is left, one marker per hidden stretch. No match, or a run the head and tail already
keep, leaves the window as without `focus`. No line is
rewritten — except in a diff (sniff's `diff` guard), where a changed line is never hidden for its
length: a -/+ pair over 1,024 B (an overlong line pairs with the line across its change block that
shares the longest common prefix plus suffix with it, not the one at the same position) keeps 160 B of the pair's common prefix and suffix around the
fragment that changed (the fragment itself capped at 1,024 B), an unpaired overlong body line keeps
its first and last 512 B, each cut an inline `[slim: <bytes> B hidden]`; file and hunk headers stay.
A line is hunk body only while its hunk's `@@ -a,b +c,d @@` counts are open (an omitted count is 1;
a combined diff's `@@@` counts each parent and reads a two-column prefix; `\ No newline at end of
file` counts against neither side and never splits a -/+ block; an `@@` line whose counts do not parse keeps its hunk open until
the next `diff`/`@@`/`commit <sha>` line or `---`/`+++` pair), so a `git log -p` commit header and its indented message after a file's
last hunk are prose, never context. Three shapes have no such counts to trust. A word diff has no -/+
column: in a hunk that holds a `[-old-]`/`{+new+}` mark or a lone `~` (`porcelain`) and does not read as
a plain hunk (valid prefixes, a change, counts that close exactly), every marked line is a changed line
and an unmarked one is context. A diff filtered of its `@@` lines (`git diff | grep '^[+-]'`) has its hunk
body from the `---`/`+++` pair to the next header, and a hunk filtered of its context ends at the next
`---`/`+++`/`@@`. A text cut mid-hunk opens with hunk body up to its first header.
A diff still over budget then loses whole runs of unchanged context, largest first, each run one
`[slim: <hidden> of <total> lines hidden (<bytes> B)]` line. Only when headers, prose and changed
lines alone overflow does the ranked window apply. It starts from everything hidden and keeps whole
lines by rank, each rank in document order up to its first line that does not fit: (1) a `commit
<sha>` line and its subject (the first indented message line), (2) a `diff …` line, (3) every other
line outside a hunk — `mode`, `rename`/`copy`, `similarity index`, `Binary files`, `Author:`,
`Date:`, the message body, `--stat` lines — then (4) `index`/`---`/`+++`. These ranks take at most
three quarters of `budgetBytes`; then the hunks (hunk headers, changed lines, context markers) keep
a head of up to a third of what is left and a tail of the rest; then the ranks above take any room
still free. What gives way first is the hunks' middle, then `index`/`---`/`+++`, then commit text,
then the `diff` lines of the last files, then the last commits: a `git log -p` keeps its commit list
before its files, a multi-file diff its file list before its changed lines. Each hidden stretch
between kept lines is one marker (a stretch no longer than its marker stays; adjacent markers
merge), every marker counts original lines and bytes, and the output never exceeds `budgetBytes`
once that holds one marker line. Any line over 1,024 B keeps its first and last 512 B. A diff never
takes the character window. `window` counts every cut; `meta: { hunks: [{ file, hunks, from, to }],
headers: { lines, from, to } | null }` says what went: `hunks` lists, per `diff` section that lost a
changed line (a `---`/`+++` pair opens a section where the `diff` line is gone), how many of its hunks did
(0 = the text has no `@@` line for them) and the first and last such line of the original (1-based); `file`
is the path without its `a/`-style prefix, read from the `diff` line, else from `rename to` or `---`/`+++`;
`headers` counts the hidden non-empty lines outside a hunk, `index`/`---`/`+++` left out. Neither =
only unchanged context or `index`/`---`/`+++` lines went.

**a11y** — a Playwright or Chrome DevTools MCP accessibility snapshot in its own grammar, the lines
around the tree kept verbatim. A nameless, ref-less `generic`/`none` wrapper is flattened into its
parent; a nameless leaf `img` is dropped. A run of more than k adjacent siblings with the same
skeleton (the subtree with names, refs, inline texts and urls as slots) keeps the first k and becomes
one line: `- … 46 more like the 2 above [refs e40–e361]: names "A", "B", … +34; prices $22.00–$112.00`.
Only items holding a control or a link, list items, rows and articles fold, and a run ends at the
first sibling that does not — never prose, items over 200 chars of text, landmarks, alerts, status,
dialogs or a level-1/2 heading. Names are cut at 60 chars. A YAML-quoted Playwright key
(`- 'link "Size: 5" [ref=e14]':`) is read unquoted and kept quoted. Refs are never renumbered: every
input ref is on a kept line, in a fold or cut range, or on the closing `unnamed imgs dropped: refs …`
line. With `targetBytes` the stages run until the text fits: `fold` (k=2, 12 names) → `fold1` (k=1, 6
names) → `prune` (no `/url` lines, state attrs only) → `depth` (from the deepest level up, a node's
children become one `- … N nodes below [refs …]: names …` line listing the names inside); still over
→ the last stage's text. A tree nested deeper than 512 levels is `non-a11y`. Output starts with
`<<slim-a11y>> <format> · N nodes → N lines · N folds (N nodes)`; the last line names the next call
(`browser_find` / `take_snapshot({ verbose: true })`, or `mcp__slim__lookup` on the spill). Under
10 % saved → `no-gain`. `meta: { format, nodes, folds, folded, imgs, cut }`.

## 4. Output

```ts
{
  v: 1,
  engine: 'json'|'jsonl'|'log'|'html'|'figma'|'figma-nodes'|'adf'|'text'|'a11y'|'lint'|'listing'|'csv'|'xml'|'binary'|'none',  // the engine that produced the text
  decision: 'compressed' | 'passthrough' | 'refused',
  reason?: string,      // why not compressed
  format?: string,      // diagnostic tag of a non-JSON passthrough (html | xml | svg | broken-json | text)
  text: string,         // the compressed text; on passthrough the input as a string; '' when refused
  stats: { bytesIn, bytesOut, pct, ms, stages: string[] },   // pct = saved %, one decimal, may be negative
  spill?: { kind: 'original', payload, suggestedName },      // compressed only: the input, to keep
  parts?: [{ kind: 'rows' | 'ids', payload, suggestedName }],// payloads the text cites by path
  window?: { lines_total, lines_hidden, bytes_hidden },      // text engine only
  meta?: { nodes, hidden, folded } | { hunks, headers },    // figma-nodes: visible, hidden-dropped, folded node counts; a windowed diff: its hidden hunks and headers
                                                            // a11y: { format, nodes, folds, folded, imgs, cut }
  warnings: string[],
}
```

`suggestedName` = `spillNames[kind] + sha256(payload)[0..16]` + a suffix: always `.json` for a part; for
the original, the engine's `ext` in `registry.cjs` — `.json` when the input is JSON (json, jsonl,
figma-nodes, adf), else `.txt`. The text cites a part
as `<spillDir>/<suggestedName>`, so a caller that stores parts under `spillDir` by those names makes
every handle resolve. What happens to `text`, `spill` and `parts` — a file, a database row, an HTTP
reply — is the caller's decision.

Passthrough reasons: `empty`, `engine-not-allowed`, `plain-gate`, `no-gain`, `non-json`, `error-shape`,
`number-precision`, `budget-exceeded`, `transform-error`, and per engine `non-log`, `no-signal` (a log with no line worth keeping), `non-figma`,
`non-figma-nodes`, `non-adf`, `non-a11y`, `non-lint`, `non-listing`, `non-csv`. Refused reasons: `bad-input`, `bad-option`, `too-large`, `binary`.

## 5. Guarantees

- **Deterministic**: the same input and options give the same result, byte for byte, apart from
  `stats.ms` — and, when `maxMs` is positive, apart from whether the budget elapsed. With `maxMs: 0`
  the whole result except `stats.ms` is reproducible, input that reaches the stack limit (next point) apart.
- **Same text across platforms**: the same package version, input and options, with `maxMs: 0`, give the
  same `text` on macOS arm64, Linux arm64 and Linux amd64. This was checked on Node 22. Focus matching and
  lower-casing use the Unicode tables of Node, so another Node line can differ there. Media output (§5a)
  depends on the backend and is outside this promise. Known exceptions:
  - Input that reaches the stack limit. The platform, and the stack the caller already uses, decide between
    a result and `passthrough` / `transform-error`. Known case: nesting deeper than about 1,000 levels.
    One line with more than 2 to 3 million repeats of a short token (`[a] ` fields of a log line, escaped
    pairs in a quoted a11y name) reaches the limit of the regular-expression engine instead. The text comes
    back unchanged, as `transform-error` or, for the log line, as engine `none` / `empty`.
  - A linear gradient (figma-nodes) whose angle is within about 1e-12 of N.NN49999995 degrees, the edge
    where its rounding turns. It can print 0.01 degree apart.
- **Never throws**: bad input or options come back `refused` with a reason; an engine failure comes back
  `passthrough` / `transform-error`.
- **No I/O** (`media-backend.cjs` excepted, §5a): no filesystem, network, environment, stdin/stdout,
  child processes or logging. `Date.now` is read only for `maxMs` and `stats.ms`; no timers are started;
  no global is touched.
- **Memory**: about 6× the input at peak (the text, its parse, and the per-stage copies).

## 5a. Media planning (`media.cjs`, beside compress())

Images and video are binary, so `compress()` refuses them (`binary`). `media.cjs` is a separate pure
module that only **plans** what a media file becomes for a model; a caller with a backend (ffmpeg,
sips, ImageMagick, or the JS codecs below) runs the plan. It reads no file and runs nothing.

- `kindOf(head: Buffer) → { kind: 'image'|'video', format } | null` from the first bytes (64 are
  enough): images `png`, `jpeg`, `gif`, `webp`; video `mp4`, `mov` (ISO-BMFF `ftyp`, still-image
  brands such as `heic`/`avif` excluded → `null`), `webm`, `mkv`, `avi`.
- `target(facts, opts) → rel | null`: the first output's path relative to the input's directory,
  from `kind`, `name` and `ext` alone (no probe, no bytes beyond the kind), so a caller can run its
  Write permission check on exactly the path the backend will write: an image is
  `<name>.<longEdge>.jpg` whatever its format; a video is `<name>.frames/001.jpg`. An image whose
  name is already such a target (`<stem>.<longEdge>.<jpg|jpeg>`, any case) is its own target, so
  `target` of a target is itself. `null` without a name or a media kind.
- `plan(facts, opts)` with `facts = { kind, format, name, ext, width, height, durationS, rotation, bytes }`
  (what a probe measured; `name` is the basename without its extension; `width × height` are the
  stored dimensions and a quarter-turn `rotation` in degrees, from a display matrix or EXIF
  orientation, swaps them to the displayed ones; `bytes` is the input's size, absent = under the
  byte cap) and `opts = { longEdge = 1568, everyS = 2, maxFrames = 24, scene = false, maxBytes = 153600 }`:
  - image → `{ kind, outputs: [{ rel }], source: { w, h }, scale: { w, h }, resized, same, steps,
    quality, maxBytes }` (`source` is the displayed size, `scale` the first step's size): long edge
    capped, aspect kept, never upscaled. `same: true` when the image is within the long edge, has no
    rotation, its extension names its format (`png`, `jpg`/`jpeg`, `gif`, `webp`) and `bytes` is
    within `maxBytes` (an input named as a target skips the byte check: a copy is final): `rel` is
    the input's own basename and nothing is written. Otherwise `rel` is `target(facts, opts)` and the
    image is re-encoded there as a JPEG at `quality` (60); an animated GIF keeps its first frame and
    transparent pixels become white. `steps: [{ longEdge, w, h, resized }]` is the first fit, then each of
    1280, 1024, 800, 640 px below it: the backend encodes them in order and stops at the first copy
    within `maxBytes`, keeping the last one even over it. An input named as a target that is not
    `same` → `{ refused: 'copy-unfit' }` (re-encoding it would overwrite the input).
  - video → `{ kind, dir: '<name>.frames', outputs: [{ rel: '<name>.frames/NNN.jpg', t }], source,
    scale, resized, interval, scene }`: one frame every `everyS` seconds from t = 0, at most
    `maxFrames`; a clip longer than `everyS × maxFrames` widens the interval to
    `duration / maxFrames` so the frames span the whole clip. `scene: true` lists `maxFrames` slots with `t: null` and `interval: null` (the
    backend writes as many as the cuts give).
  - no `name`, missing or non-positive dimensions, or a video without a duration → `{ refused: 'no-probe' }`;
    a kind other than image / video → `{ refused: 'not-media' }`.
- `figureLine(bytesIn, bytesOut, frames)` → `media: <in> B → <out> B (-NN%) frames=N` (whole percent,
  `+` when the outputs outweigh the input): the figure of a video's frames.
- `imageLine(name, bytesIn, bytesOut, longEdge, backend?)` → `view <name>: <in> → <out> (-NN%) · <longEdge> px · jpeg[ · <backend>]`
  (sizes as `900 B`, `96 KB`, `2.3 MB`, 1 KB = 1024 B): the figure of an image copy. `backend` is the
  name the caller's backend answers (`ffmpeg`, `magick`, `js`); `sips` or none leaves the figure bare.
- `shrinkFigure(bytesIn, bytesOut, longEdge, backend?)` → `<in> → <out> (-NN%) · <longEdge> px · jpeg[ · <backend>]`:
  `imageLine`'s figure without the name (the MCP image-block line uses it).
- `sameLine(name, bytesIn, longEdge)` → `view <name>: <in> · <longEdge> px — fits, no copy`: the figure
  of a `same` image.

### The backend (`media-backend.cjs`)

The one engine file with I/O: it reads the input, runs the plan with the first backend it finds and
writes the outputs. It never throws. §9 says which program each media kind needs.

`normalize(file, opts)` takes the plan options above (`longEdge`, `everyS`, `maxFrames`, `scene`,
`maxBytes`) and:

| option | default | meaning |
|---|---|---|
| `allowedOut` | required | the path the caller permits. It must equal the first output (`target()` in the output folder), else nothing is started or written. |
| `env` | `process.env` | `PATH` finds the programs, `SLIM_MEDIA_BACKEND` forces one. The program gets this environment whole. |
| `timeoutMs` | 30000 image, 100000 video | limit for the probe and the run together; the probe never gets more than 10 s of it. A program still running at the limit is stopped and the result is `refused`: `no-probe` in the probe, `backend-failed` in the run. The `js` backend is synchronous: it checks the limit only between steps, so a decode or encode already running is not interrupted. Past the limit it stops at the copy it has: a normal `compressed` result that can be over `maxBytes`. |
| `outDir`, `outName` | the input's folder and stem | where the outputs go, and under which stem. |
| `reuse` | `false` | write nothing: answer with the outputs of an earlier run that are newer than the input. |

- Done → `{ decision, figure, text, kind, format, backend, bytesIn, bytesOut, frames, outputs: [{ path,
  bytes, t? }], source?, scale? }`. `decision` is `compressed`, `passthrough` (a `same` image: the input is
  its own output) or `cached` (`reuse`). `backend` (`ffmpeg`, `sips`, `magick`, `js`) is the one that
  measured and wrote the outputs; `figure` is one of the figure lines above; `t` is a frame's second,
  absent with `scene`; `source` and `scale` are the displayed size and the output's, `{ w, h }`, for an image
  written or passed as itself.
- Refused → `{ decision: 'refused', reason, figure, text, bytesIn, bytesOut: 0, frames: 0, outputs: [] }`,
  plus `kind`, `format` and `backend` once they are known. `figure` and `text` are the message in one line.
  Reasons: `unreadable`, `not-media`, `no-backend`, `write-denied`, `no-probe`, `copy-unfit`, `not-reused`,
  `out-taken` (a link, or a folder holding files slim did not write), `backend-failed`, `error`, and the
  codecs' `png-*` / `jpeg-*`.
- Video frames go to a `<name>.frames` folder marked with the file `.slim-frames` (`FRAMES_MARK`). A
  later run clears old frames only in a folder with that mark.
- `backend(env)` → the backend a run would use, or `null`; `probe(backend, file, env)` → the facts a plan
  needs, or `null`; `headOf(file)` → the first 64 bytes for `kindOf`, or `null`; `NO_BACKEND` is the
  message of `no-backend`.

The JS backend runs pure codecs under `engines/codec/` (Buffer in, Buffer out, Node built-ins only):

- `png.cjs`: `decode(buf) → { w, h, rgb } | { refused: 'png-invalid'|'png-interlaced'|'png-too-large' }`
  (8-bit RGB, w·h·3 bytes; colour types 0/2/3/4/6 at any legal depth, 16-bit → high byte; alpha
  flattened on white; Adam7 refused; over 40 MP refused) and `header(buf) → { w, h, depth, type, interlace } | null`.
- `resize.cjs`: `resize({ w, h, rgb }, longEdge) → { w, h, rgb }`, an area-average downscale to the long
  edge (sizes rounded as `plan` rounds them), never an upscale.
- `jpeg-encode.cjs`: `encode({ w, h, rgb }, quality) → Buffer`, a baseline 4:4:4 JFIF JPEG (vendored
  jpeg-js encoder; licence in the file header).
- `jpeg-decode.cjs`: `decode(buf) → { w, h, rgb } | { refused: 'jpeg-too-large'|'jpeg-color-unsupported'|'jpeg-decode-failed' }`
  (baseline and progressive; EXIF orientation applied, so 5–8 swap w and h; over 40 MP refused, and over the 512 MB decode
  budget, which a 4:4:4 JPEG reaches at about 25 MP;
  vendored jpeg-js decoder, pdf.js lineage; licences in the file header) and
  `orientationOf(exifPayload) → 1..8`.

## 5b. JSON narrowing (`jq.cjs`, beside compress())

A caller that wants one part of a JSON document asks `jq.cjs` for it before any engine runs (slim's
view tool does, for its `jq` argument). Pure; it requires only its siblings.

- `narrow(text, src)` →
  - `{ decision: 'narrowed', text, value, diags }`: `value` is what the expression selects and `text`
    is `JSON.stringify(value)`; `diags` name the terms that resolved nothing (each one `null` in the
    value);
  - `{ decision: 'whole' }`: the expression selects the whole document (`.`, `..`, `.[]`, `. | .`,
    `., .`), so there is nothing to narrow;
  - `{ decision: 'refused', reason, message }` with `reason` one of `jq-unsupported` (the message
    names the first unsupported token), `jq-not-json`, `number-precision` (the source holds integers
    `JSON.parse` would round, so a re-serialized value would carry different numbers) and `jq-miss`
    (no term resolved anything; the message names where the walk died and what was addressable
    there: `jq: 'issuez' not found at top level; keys: total, issues`).
- The source is JSON, JSON lines (an array of the rows) or one dominant markdown fence holding either.
- The grammar: `expr := term (',' term)*` — a multi-select answers with one array, one slot per
  term; `term := path ('|' filter)*`; `path` is a dot path (`.a.b`, `.a[0]`, `.a.[0]`, a leading
  `.` optional) with `[]` fan-out at any segment (an object fans out to its values);
  `filter := 'keys' | 'length' | a leading-dot path` (`.a | .b` ≡ `.a.b`). A filter after a fan-out
  applies per element. `keys` sorts an object's names and gives an array's indices; `length` counts
  elements, keys or code points, is a number's magnitude and 0 for null. A path segment names an
  object's own key or an array's index only (`.constructor`, `.__proto__` on an object without that
  key, or `.length` on an array or a string, is a miss). Inside a fan-out a missing key is `null`,
  as in jq. Recursive descent, `//`, `?`, function calls, quoted keys, literals and
  comparisons are refused, never guessed at.
- `parse(src)`, `whole(expr)` and `evaluate(root, expr)` are the steps `narrow` runs; `GRAMMAR` is
  the one-line grammar the refusal quotes.

## 5c. Data spans in a mixed text (`spans.cjs`, beside compress())

A caller holding text that mixes prose with pasted data (slim's prompt channel) asks `spans.cjs`
where the data is, compresses each span with `compress()`, and splices the results back. Pure.

- `spans(text, { min = 8192 }) → [{ start, end, kind }]`, ordered and non-overlapping, offsets in
  UTF-16 code units, each span at least `min` UTF-8 bytes; `kind` is
  - `json` — a `{` / `[` matched to its closer (string state tracked from the opener; a raw line
    break ends a string, since no JSON string spans one) that `JSON.parse` accepts;
  - `jsonl` — two or more consecutive lines that each parse as an object or array;
  - `html` — a line opening `<!doctype html` / `<html` through the end of the first `</html>` tag
    (text after the tag on its line stays outside);
  - `log` — a run of timestamp- or level-led lines that `log.cjs`'s detector scores at 0.5 or more.
    Stack frames (`    at fn (file:1:2)`, `  File "x.py", line 3`, `Caused by`, `... N more`) join
    and may end the run; a tab- or `...`-led line only joins it, and the run ends at its last log line
    or stack frame, so an indented line of prose after the paste is never inside it;
  - any of the four for the body of a fenced block (```` ``` ```` / `~~~`), by `sniff()`; the fence
    lines are not part of the span, and a fence whose body is anything else is not mined at all.
- Never a span: prose; anything under `min`; a span holding `<<full=`, a stub mark or a `slim:` stats
  line, or followed within 400 characters by
  such a stats line or handle (already compacted text); JSON after an opener of at least `min` bytes of
  remainder that never closes (a truncated paste).
- The JSON scan's work is bounded by `8 × text.length + 65536` steps; an adversarial text that
  exhausts it gives `[]`. `jsonBlobs(text, min) → { blobs: [{ start, end }], openAt, bailed }` is that
  scan alone (a caller re-checks its output with it: slim's prompt channel refuses a rewrite that
  still holds a parseable JSON span of `min` bytes).

## 6. Versioning

`Result.v` is the contract version. A new engine, a new option or a new result field is a minor change
and keeps `v: 1`; changing the meaning or shape of an existing field bumps `v`. A new suffix inside an
engine's rendered text is minor too: figma-nodes' `; modes …` on a bound value (slim 0.8.0) kept
`v: 1`.

The package `slim-engines` (§9) has its own semver, apart from the plugin's. Its major is the contract
version: `Result.v` 1 is package 1.x.y. What this section calls minor is a minor, and so is a new entry or
export; any other released change is a patch. A change that breaks a caller anywhere in the package (an
entry or export removed, a type narrowed, a higher Node floor) is a major, so it bumps `v` too. Rendered
text may change in any version: a caller that stores output hashes pins the exact version. §5 says on which
platforms one version gives the same text.
A released archive is never replaced (§9). `tests/slim-engines.mjs` pins the major to `VERSION`.

Adding an engine is one file exporting `{ id, run(text, opts, ctx) }` (`ctx.deadline`, `ctx.part(kind, payload) → citePath`,
`ctx.hint` — the input's hint, `{}` when absent),
one row in `registry.cjs`, one rule in `sniff.cjs` and the id in `index.d.cts`. The row is the only
place the code lists the id: `index.cjs` builds its dispatch and spill suffixes from it and exports the caller flags as `REGISTRY`
(`{ [id]: { ext, fit, stub, mcp } }` — `fit`: the engine honours `targetBytes`; `stub`: a caller with a
size cap stubs a compressed text still over it instead of passing the original through; `mcp`: slim's
MCP channel runs the engine on a text sniffed as its id, else sends that text the json route), and
`tests/slim-engines.mjs` pins `index.d.cts` and the id lists of slim's hooks module and types to it.

## 7. Examples

A microservice — POST a body, get the result back as JSON. Save it as `server.mjs` in
`plugins/slim/scripts/` (or point the import at wherever `engines/` lives) and run `node server.mjs`
(`PORT` picks the port, 8080 by default):

<!-- example:server -->
```js
import http from 'node:http';
import { compress } from './engines/index.cjs';
http.createServer((req, res) => {
  const chunks = [];
  req.on('data', (c) => chunks.push(c));
  req.on('end', () => {
    const result = compress({ data: Buffer.concat(chunks), hint: { mime: req.headers['content-type'] } });
    res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify(result));
  });
}).listen(process.env.PORT ?? 8080, function () { console.log(`slim engines on :${this.address().port}`); });
```

`curl -s --data-binary @page.html localhost:8080 | jq -r .text` prints the reduced page.

slim's own Claude Code delivery (`plugins/slim/scripts/slim.cjs`) calls the library like this for a
Bash `curl` result, then stores `spill` and the cited `parts` under its spill root and appends the
recovery handle. Save it as `delivery.cjs` next to `engines/` and run `node delivery.cjs < page.html`:

<!-- example:delivery -->
```js
const fs = require('fs'), os = require('os'), path = require('path');
const { compress } = require('./engines/index.cjs');
const stdout = fs.readFileSync(0, 'utf8');
const dir = os.tmpdir();          // the spill root the parts are written to
const result = compress({ data: stdout }, {
  engine: 'html',                 // what the channel admits for this command
  budgetBytes: 12288, plainBytes: 65536, maxMs: 5000, spillDir: dir,
  spillNames: { original: 'slim-mcp-', rows: 'slim-crush-', ids: 'slim-jsx-ids-' },
});
if (result.decision !== 'compressed') process.stdout.write(stdout);
else {
  for (const s of [result.spill, ...(result.parts || [])]) fs.writeFileSync(path.join(dir, s.suggestedName), s.payload, { mode: 0o600 });
  process.stdout.write(`${result.text}\n\n<<full=${path.join(dir, result.spill.suggestedName)} original_result>>\n`);
}
```

## 8. Handles and trusted dirs (slim's delivery, not the library)

The library returns spills and parts; where they land and how text cites them is the caller's. slim's
Claude Code delivery uses this grammar, and slim itself treats a handle as real only when its path
names one of these files (a sibling plugin's untrusted-content rule uses the same set):

- `<<full=<abs path> original_result>>` — the whole original (a stats line sits right before it);
  `<<full=<abs path> original_block>>` — one block's original in a multi-block result;
  `<<full=<abs path> N_rows_offloaded>>` — the rows the crusher dropped; `ids=<abs path>` — Figma's
  id map; `full=<abs path>` — the line after a `<<slim stub>>` head and its stats line.
- Trusted dirs: the spill root (`SLIM_DIR`, else the OS temp dir), the host's
  `<config>/projects/<dir>/<session id>/tool-results/`, and the prompt channel's durable
  `<project root>/.claude/slim/prompt/` (the main checkout's root for a linked worktree; slim writes
  `.claude/slim/.gitignore` holding `*` when it creates the dir, and never overwrites one already there).
- Names: `slim-mcp-<sha16>[-<8 hex>].json|txt` (originals), `slim-crush-<sha16>.json` (rows; `.txt` for a view's compact text),
  `slim-jsx-ids-<sha16>.json` (id maps) in the spill root; `slim-prompt-<sha16>[-<8 hex>].json|txt`,
  `slim-prompt-rows-<sha16>.json`, `slim-prompt-ids-<sha16>.json` in the prompt dir; the report log
  is `slim-debug.log` in the spill root. These names are a wire format: other plugins
  key on these names, so a rename changes this section first.
- The spill root is absolute: a leading `~/` in `SLIM_DIR` is expanded, any other relative value falls
  back to the OS temp dir, so every handle names an absolute path.
- Stats line, right before a handle or as a stub's second line:
  `slim: compressed|stub <in> B → <out> B (−NN.N%)` (`+` when it grew; thousands with commas). The
  `→` figure is the exact byte size of the value it sits in. `<<slim-jsx>>` opens the figma
  engine's output (§3) and counts as already compact too.
- A `<<slim stub>>` names its recovery as `mcp__slim__view({ path: <full> })` (with
  `jq: "<jq-path>"` in §5b's grammar for JSON) or a windowed Read (offset/limit) of the `full=` file.

## 9. Install as a package

This folder is also the npm package `slim-engines`. A release attaches its archive, and the install names
the archive's address:

```
npm install https://github.com/domaine-oleksandr-kever/claude-plugins/releases/download/slim-engines-v<version>/slim-engines-<version>.tgz
```

The package is not on the npm registry, so install it by address only. `node scripts/pack-engines.cjs --out
<dir>` makes the archive and prints its `sha512-…` hash, and the release notes carry that hash. npm writes the
address and the hash to `package-lock.json`. Compare the two hashes once; after that `npm ci` refuses an
archive that changed. So an asset is never replaced under an existing tag: a changed archive breaks every
lockfile that pins it, and a fix is a new version (§6).

The package needs Node 22 or later and has no dependencies. It has no install scripts, so it works with
`npm ci --ignore-scripts`. It is CommonJS with types, and named imports
work from ES modules. A TypeScript program needs `@types/node`, and `module` set to `nodenext` or
`commonjs` (or a bundler).

| entry | holds | file system, processes |
|---|---|---|
| `slim-engines` | `compress`, `sniff`, `peek`, `spans`, `jsonBlobs`, `VERSION`, `ENGINES`, `REGISTRY` | never |
| `slim-engines/media` | media planning (§5a) | never |
| `slim-engines/jq` | JSON narrowing (§5b) | never |
| `slim-engines/spans` | data spans (§5c) | never |
| `slim-engines/media-backend` | `normalize` and its helpers (§5a) | yes: `fs`, `child_process` |

No other file is an entry; the codecs are not one either.

Compress a file (`node compress.mts ticket.json`; Node 22.18 or later runs TypeScript as it is):

<!-- example:package -->
```ts
import { readFileSync } from 'node:fs';
import { compress } from 'slim-engines';

const result = compress({ data: readFileSync(process.argv[2]) }, { maxMs: 0 });
console.log(result.decision, result.stats.pct, result.text.length);
```

Resize a picture, or take frames from a recording (`node shrink.mts recording.mp4`):

<!-- example:package-media -->
```ts
import path from 'node:path';
import { kindOf, target } from 'slim-engines/media';
import { headOf, normalize } from 'slim-engines/media-backend';

const file = path.resolve(process.argv[2]);
const head = headOf(file);
const media = head && kindOf(head);
const { dir, name, ext } = path.parse(file);
const first = media && target({ kind: media.kind, name, ext: ext.slice(1) });
if (first) {
  const r = normalize(file, { allowedOut: path.join(dir, first) });
  console.log(r.decision, r.figure, r.outputs.map((o) => o.path));
}
```

The media backend installs nothing. It uses the first of these that it finds on `PATH`, and a failed run
does not try the next one. `SLIM_MEDIA_BACKEND` (`ffmpeg`, `sips`, `magick` or `js`) forces one.

| backend | needs | images | video (mp4, mov, webm, mkv, avi) |
|---|---|---|---|
| `ffmpeg` | `ffmpeg` and `ffprobe`; `scene: true` needs ffmpeg 5.1 or later | png, jpeg, gif, webp (still) | yes |
| `sips` | macOS | png, jpeg, gif, webp; metadata stays in the copy | no |
| `magick` | ImageMagick (`magick`, else `convert`) | png, jpeg, gif, webp | no |
| `js` | nothing, always there | png up to 40 MP, not interlaced; jpeg up to 40 MP (about 25 MP for 4:4:4), no unsupported colour mode (§5a) | no |

A video without `ffmpeg`, or a gif or webp with only the `js` backend, is refused as `no-backend`:
`media: no backend (install ffmpeg)`.

The `js` backend blocks the thread, and `timeoutMs` cannot interrupt it. A caller that must never run it
passes `env: { ...process.env, SLIM_MEDIA_BACKEND: 'ffmpeg' }`. Then `ffmpeg` with `ffprobe` is the only
backend: when one of the two is missing, `normalize` refuses with `no-backend`, writes nothing and never
falls back to `js`. Spell the value exactly: an unknown one is ignored, and the first backend found runs. The
caller reads the outcome from `backend`, `bytesOut`, `outputs` and, for an image, `scale` (`w`, `h`). Two
options set the size: `longEdge` (px), and `maxBytes` for an image copy, which the last step (640 px, or the
first fit when that is smaller) may still exceed (§5a). An image copy can be larger than its input and still
be `compressed`: a still WebP went from 22,916 B to 48,054 B. A caller that wants a saving compares
`bytesOut` with `bytesIn`.
