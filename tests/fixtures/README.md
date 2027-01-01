# json-slim fixtures

These files are the inputs for the `reduction:*` cases in `../json-slim-fixtures.mjs`. They are
also the inputs for the M1 byte-reduction measurements in `MCP-COMPRESSION-PLAN.md`. Secrets are
scrubbed: emails are redacted, and the files contain no tokens.

| File | Source | Shape | Notes |
|---|---|---|---|
| `jira-issue-ELC-104.json` | **real** — getJiraIssue (read-only) | issue w/ 55 customfields, 14 ADF nodes, 8 comments, 60-entry changelog | rich-read shape (renderedFields dropped); **75.5%** reduction (ADF→md + null-drop + changelog array crush 60→16) |
| `jql-search-ELC.json` | **real** — searchJiraIssuesUsingJql | 20 same-shape issues | realistic field projection; issues array crush 20→15; 61% reduction |
| `figma-metadata-3326-39542.xml` | **real** — Figma dev-mode `get_metadata` | XML node tree | kept for the record — NOT JSON, so json-slim passes it through (see M1 Figma finding) |
| `figma-variable-defs.json` | **real** — Figma dev-mode `get_variable_defs` | flat token object | ~0% reduction (flat, no arrays) |
| `figma-design-context.jsx` | **real** — Figma dev-mode `get_design_context` (node `13920:240398`), lines 494–712 of the 211 KB payload | generated React/Tailwind JSX | the M13 `jsx` stage: className dictionary + node-id legend + ×N sibling fold; **~64%** on this excerpt (moves ±0.1pp with the spill DIRECTORY path length in the ids= header; the filename itself is a fixed-length content hash), **76.5%** on the whole 211 KB payload (**77.3%** on the 219 KB envelope as captured) |
| `mcp-envelope-jira.json` | **synthetic** — getJiraIssue shape, spilled as the MCP content-block envelope | `[{"type":"text","text":"<pretty-printed issue JSON>"}]`: 2 ADF docs, 6 ADF comments, avatar/self links, null customfields | the M14 envelope rail — the shape the mcp-slim hook spills a whale ORIGINAL in, which the CLI used to decline at 0 %; **83%** reduction on the envelope's own bytes (adf→md + null/avatar drop). No client content: the live case that motivated it was a real ticket read |
| `figma-node-rest.json` | **synthetic** — Figma REST `/v1/files/:key/nodes` shape | PLP frame w/ 60 repeated product-card instances | grounded in the real node's repetition; 76.8% reduction. The dev-mode MCP does not emit large JSON node trees; the REST API does (Phase 2). |
| `figma-variables-local.json` | **synthetic** — Figma REST `/v1/variables/local` shape | 2 collections (`Core` w/ Light+Dark modes, `Primitives` w/ one), 7 variables: colours, floats, and a `VARIABLE_ALIAS` chain | the `--variables` input of `figma-node-slim.cjs` (`tests/figma-node-slim-fixtures.mjs`): it NAMES the `boundVariables` ids, so a binding reads `$Collection/Group/Name (<node value>)`, and the alias rows pin the follow-the-chain rule. Its `Core/Space/Gutter` is deliberately 20 against the fixture node's own gap of 12 — that is the `; var default <v>` discrepancy row. No client tokens — names and values are invented. |

`figma-node-rest.json` is also the size gate of `tests/figma-node-slim-fixtures.mjs`, the suite of
the REST-path compactor. The reduction is **84.2%** (192,234 B → 30,464 B of markdown build tree).
Nothing folds in this file. Each of the 60 cards changes the colour by one step, so the cards have
60 really different styles. The sibling fold rail never merges siblings with a different structure,
size, layout or style, so it correctly refuses these cards. The synthetic `fold:*` rows of the suite
test the fold itself.

`figma-design-context.jsx` is 28 KB, not a few KB, because the jsx stage saves bytes across
siblings. Two adjacent Comparison Column subtrees are the smallest real excerpt that still has
these three parts: a repeated className dictionary that is worth a legend, the `$N` var-token pass
and a ×N fold. A smaller excerpt drops the ratio to ~0.3, and the assertions fail. The full capture
is 211 KB of JSX inside a 219 KB MCP envelope. It stays out of the repo, at
`.claude/tasks/mcp-compression/figma-captures/` (excluded from git).

`../parity/fixtures/smart_crusher/` holds the 17 SmartCrusher parity fixtures of Headroom. We
copied them without changes (Apache-2.0; see `../parity/NOTICE`). They define the contract for the
port of the array crush.

## slim channel fixtures

These files are the inputs for `../slim-engines.mjs`, for the engine suites (`../html-`, `../a11y-`,
`../lint-`, `../listing-`, `../csv-slim-fixtures.mjs`) and for the per-channel rows of
`../slim-fixtures.mjs`. All of them are synthetic, and none comes from third-party content.

| File | Source | Shape | Notes |
|---|---|---|---|
| `page.html` | **synthetic** — `plugins/slim/evals/_shared/make-page.cjs` | ~60 KB storefront page: 40-link nav, article (h1–h3, lists, a table, `pre`), 30 distinct article links plus repeats, 6 `<script src>`, an inline style carrying `SENTINEL-STYLE-9Q`, an inline script, an svg, a footer | the html engine (~68% saved) and the Bash curl / WebFetch rows; `slim-engines.mjs` EF holds it equal to the generator's output |
| `app.log` | **synthetic** — `plugins/slim/evals/_shared/make-log.cjs` | 2000-line application log, mixed levels, repeated warnings, six ERROR lines and a `java.lang.IllegalStateException` with an 8-frame trace at line 1412 | the log engine (every error and the whole trace kept, ` ×N` dedupe); EF holds it equal to the generator's output |
| `test-output.txt` | **synthetic** — hand-written jest run | 8 suites, one failing assertion with its code frame, console noise, the `Tests:` totals | must stay untouched: the test-output guard sends it to the plain-text window only, and only above `SLIM_PLAIN_BYTES` |
| `git-diff.txt` | **synthetic** — hand-written | 15 file diffs, the first an HTML/Liquid hunk with `<head` in its first 2 KB | must stay untouched (the diff guard runs before the html rule) |
| `theme-check.txt` | **synthetic** — script-built once | ~21 KB theme-check text report: 120 offences over 20 Liquid files, each with the quoted source line (`{% render … %}`, `{{ … }}`) and a severity summary | the MCP route must sniff it as `template` text and pass it through (stub over the limit), never log-compress it (`slim-fixtures.mjs` MS1) |
| `playwright-snapshot.txt` | **synthetic** — script-built once | ~20 KB Playwright MCP `browser_snapshot` text: page header lines, then a fenced YAML accessibility tree of a 48-card product grid with `[ref=eN]` refs | the a11y engine on MCP (`slim-fixtures.mjs` MS2/MS4, `a11y-slim-fixtures.mjs`): 20,722 B → 2,857 B |
| `jql-nodes-ELC.json` | **synthetic** — `plugins/slim/evals/_shared/make-jql-nodes.cjs` | ~297 KB Atlassian MCP JQL search in the `{issues:{nodes:[50]},context}` shape: ELC-1401…ELC-1450, each with a 1.5–4.2 KB lorem markdown `description`, invented people and hosts | no crush signal (unique rows), so only the `targetBytes` trim and fit stages bring it under the 32,768 B stub limit; EF holds it equal to the generator's output |
| `a11y-plp.txt` | **synthetic** — `plugins/slim/evals/_shared/make-a11y.cjs plp` | ~23 KB Playwright MCP snapshot: header, filter form (two `[checked]`), three sections of 16 product cards (one sold out and `[disabled]` per section, a nameless badge img and a ref-less wrapper per card), pagination | the a11y engine (`a11y-slim-fixtures.mjs`, `slim-fixtures.mjs` MS4): 23,230 B → 9,081 B; under a 4 KB target every fit stage runs |
| `a11y-plp-devtools.txt` | **synthetic** — `make-a11y.cjs plp-devtools` | ~24 KB the same page as a Chrome DevTools MCP `take_snapshot` (`uid=1_N role "name" attr` lines) | 24,308 B → 9,633 B |
| `a11y-pdp.txt` | **synthetic** — `make-a11y.cjs pdp` | ~13 KB product page: gallery of nameless thumbnails, size / shade radios with `[checked]` / `[disabled]`, quantity, an `[expanded]` accordion, 8 recommendations, 10 long reviews | 13,048 B → 9,447 B; the reviews (prose) never fold |
| `a11y-cart.txt` | **synthetic** — `make-a11y.cjs cart` | ~6 KB page header behind an open cart drawer `dialog` with 8 line items | 6,215 B → 2,801 B |
| `a11y-docs.txt` | **synthetic** — `make-a11y.cjs docs` | ~10 KB documentation article: headings, long paragraphs, code lines, a 6-link nav | must come back `no-gain` (prose saves under 10 %) |
| `eslint-stylish.txt` | **synthetic** — script-built once | ~36 KB ESLint stylish report: 400 problems (228 errors, 172 warnings) over 30 files under `/home/dev/shop-theme/src/`, 9 rules, one rule-less parsing error, the `✖ 400 problems` and `--fix` summary lines | the lint engine (`../lint-slim-fixtures.mjs`): sniffed `lint`, ~75% saved, every kept `file:line:col` in the input, header counts equal the summary; Bash `npx eslint` and MCP rows |
| `lint-theme-check.txt` | **synthetic** — script-built once | ~14 KB theme-check text report without quoted source lines: 120 offences (`[level] file:line:col Check: message`) over 20 Liquid files, 7 checks, the `files inspected, … offenses detected` summary | the lint engine on theme-check; the Bash `shopify theme check` and MCP rows. `theme-check.txt` (above) quotes Liquid and stays `template` |
| `tsc.txt` | **synthetic** — script-built once | ~5.5 KB `tsc --noEmit` output: 60 errors (`file(line,col): error TSnnnn: message`) over 14 files, 5 codes, `Found 60 errors in 14 files.` | the lint engine on tsc: locations kept as `file(line,col)`, quoted names shown per location; under the Bash 8,192 B lint gate |
| `listing-theme-find.txt` | **synthetic** — script-built once (seeded) | ~66 KB `find . -type f` of a Shopify theme repo: 2,300 paths in filesystem order, 1,350 assets, 410 snippets, 260 sections, small `config/`, `layout/`, `templates/customers/` | the listing engine (`listing-slim-fixtures.mjs`, `slim-fixtures.mjs` Cb17): 67,371 B → 1,703 B, big directories folded to histograms, small ones listed whole |
| `listing-node-modules-ls-R.txt` | **synthetic** — script-built once (seeded) | ~55 KB GNU `ls -R node_modules`: 60 packages × `lib/`, `lib/internal/`, `dist/`, `dist/esm/`, 301 directories | the deep case: 32,317 B at the first stage, 19,506 B after `fold4` → `fold0` under a 30,000 B target |
| `listing-tree.txt` | **synthetic** — script-built once (seeded) | ~16 KB `tree` output with the non-breaking spaces of a UTF-8 locale: 7 theme directories, one nested, and tree's `8 directories, 464 files` summary | box-drawing parse; the summary stays verbatim under the header |
| `listing-small.txt` | **synthetic** — hand-shaped | a 50-line `git ls-files`, every directory at most 6 files | nothing to fold → `no-gain` |
| `inventory.tsv` | **synthetic** — script-built once | ~38 KB TSV, 640 warehouse rows × 8 columns: quoted `"Austin, TX"` locations, ISO dates, a `note` column mostly empty, one quoted note holding a line break | the csv engine's TSV and quoted-comma case (`csv-slim-fixtures.mjs`), and the csv Read / MCP / WebFetch / @-file rows of `slim-fixtures.mjs` (C-csv) |
| `prices-eu.csv` | **synthetic** — script-built once | ~16 KB `;`-separated price list, 320 rows × 7 columns, European decimals (`1.299,00`, `0,342`) and `ja`/`nein` | the csv engine's delimiter-first rule: `;` wins over the decimal commas, and the number columns read as numbers |
| `small.csv` | **synthetic** — script-built once | 15 lines, 4 columns | under the 20-record detection floor (sniffs as prose); forced through the csv engine it is `no-gain` |
| `sync-commas.log` | **synthetic** — script-built once | ~39 KB, 400 log lines with a millisecond comma and two commas per message, so every line has the same comma count | must stay `log`: the csv header rule refuses a first row that starts with a date |

`plugins/slim/evals/_shared/make-products-csv.cjs` makes the product export at run time, as with
`orders.json` below. The export has 12,480 rows (~2.3 MB, 14 columns, quoted `Body (HTML)`).

## xml engine fixtures

These files are the inputs for `../xml-slim-fixtures.mjs`. A script built them once. They are
synthetic, and the store, products and hosts are invented.

| File | Shape | Notes |
|---|---|---|
| `merchant-feed.xml` | ~144 KB Google Merchant feed: RSS 2.0 with the `g:` namespace, 120 `<item>`s, nested `g:shipping`, 1–4 `g:additional_image_link`s per item, `g:sale_price` on every fifth | two shapes (×96, ×24) with their samples; prefixes kept; the 235-char descriptions elided in samples |
| `rss-feed.xml` | ~52 KB RSS 2.0 blog feed: 40 items, `guid isPermaLink`, an `atom:link`, CDATA HTML bodies | one uniform record list; CDATA bodies elided to a length |
| `icon-snippet.liquid` | a theme snippet: an inline `<svg>` with `{% if %}` branches and a `{{ … \| t }}` title | must sniff as `template` and stay untouched |

The suite generates the sitemap with 50,000 URLs (~8.9 MB) and the Inkscape SVG (~430 KB) at run
time. `figma-metadata-3326-39542.xml` (above) is the Figma `get_metadata` row; the engine keeps
every node id.

`plugins/slim/evals/_shared/make-orders.cjs` makes the 300 KB Read row and the `orders.json` of
the eval at run time. `jql-nodes-ELC.json` is the only committed fixture of that size, because the
delivery suite reads it as a file.


## slim-engines-package

`slim-engines-package/` holds the caller of the npm package `slim-engines` for
`../pack-engines-sim.sh`. The suite runs `check.mts` in a container where the packed archive is
installed, and only type-checks `types.mts` and `types-commonjs.cts`. The pictures and recordings it reads
are made in the container (`check.mts png`, `ffmpeg`), so none is stored here.

`gradients.json` is **synthetic**, script-built once: a Figma nodes response with 14 linear gradients, each
aimed at the angle in its name, N.NN5 degrees. The last bits of `Math.atan2` differ per platform there.
`../slim-engines.mjs` (`EN-gradient-angle`) pins the printed angles, and `../pack-engines-sim.sh` compares
the hash of the text between the host and the container.
