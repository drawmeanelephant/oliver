---
title: Cooklang design contract
published_at: 2026-08-13T00:00:00Z
summary: "Design and provenance contract for the first-class Cooklang (.cook) frontend: bytes in, a typed Recipe out."
---

# Cooklang frontend: design contract

Status: **CK1 — design and provenance contract** (see docs/WORK-LEDGER.md).

Oliver gains a first-class Cooklang (`*.cook`) frontend: bytes → a typed
`Recipe` semantic model with precise source spans and structured
diagnostics, plus an optional deterministic HTML rendering policy. This
document records the source hierarchy, the provenance of every upstream
artifact used, the chosen design, and the boundary between Cooklang
language semantics and ecosystem application behavior.

## 1. Mission and boundary

Oliver parses Cooklang. It does not cook.

```
Oliver:  bytes -> typed Recipe semantics -> optional deterministic
         serialization/rendering
Boris:   files, metadata authority, graph, recipe-reference resolution,
         templates, routes, publication, indexes, collection semantics,
         output policy
```

- Cooklang parsing has **no filesystem, network, or global-state
  dependencies**. Recipe references (`@./sauces/Hollandaise{150%g}`) are
  parsed as semantic references — the path string is preserved; resolving
  it against a recipe corpus is a consumer responsibility.
- The current spec's YAML front matter is recognized at its boundary and
  preserved as a raw borrowed payload with exact spans. By default
  Oliver does **not** parse arbitrary YAML (it has no reference YAML
  layer, and faking a subset would corrupt Boris's metadata authority).
  With the shared frontmatter extension on
  (`ParseOptions.frontmatter = .yaml`, docs/FRONTMATTER.md), the payload
  is additionally parsed into `Recipe.metadata` under a documented,
  bounded Oliver-chosen subset — never faked, out-of-subset payloads
  stay raw with a diagnostic. The canonical conformance harness
  (a dev-only tool) reads the corpus's flat `key: value` forms only.
- Application/ecosystem behavior — shopping lists, checked state, pantry,
  aisles, image discovery, collection indexing, search, meal scheduling,
  scaling *application logic*, publication — is explicitly out of scope
  (conventions.md documents these as ecosystem conventions, not language).
  `.menu` files are valid Cooklang (sections + recipe references) and parse
  through the same frontend; no meal-planning logic is built.

## 2. Source hierarchy and provenance

The mission's hierarchy, with the exact upstream artifacts used:

1. **Published language specification** — https://cooklang.org/docs/spec/
   (fetched 2026-08-13): ingredients, steps, comments, metadata,
   cookware, timers, notes, sections, shorthand preparations, recipe
   references.
2. **Formal EBNF** — `cooklang/spec` `EBNF.md`, commit
   `6c4788644004e604ae1da110af6d2400e3c9c7b0` — **explicitly marked
   "WIP, the EBNF is outdated and doesn't contain latest changes yet"**
   (recorded conflict in §4). The later `EBNF.md` revision at commit
   `585b13966189112ddcdceeadb37bfdbf64d6dc6a` was consulted on
   2026-12-04 only as a cross-check for issue #209: its `name start` /
   `name item` rules likewise permit punctuation inside braced names and
   exclude the token sigils. That consultation does not re-pin the corpus
   or adopt unrelated newer grammar.
3. **Canonical test corpus** — `cooklang/spec` `tests/canonical.yaml`
   (`version: 7`), same commit, **MIT licensed** (LICENSE in the same
   repo). 60 tests covering text/ingredient/cookware/timer semantics and
   metadata. Fetched via raw.githubusercontent.com at the pinned commit;
   provenance recorded in docs/CLEANROOM.md session 21 and this doc.
4. **Official examples/user docs** — `cooklang/spec` `examples/*.cook`
   (4 recipes), same commit.
5. **Conventions documentation** — `cooklang/spec` `conventions.md`,
   same commit — used **only** for explicitly conventional behavior
   (`.menu` files, scaling semantics that must be *preserved*, canonical
   metadata keys). Scaling *application logic* is deferred.

Released spec proposals used for the current syntax of features absent
from the corpus and the outdated EBNF (both marked **Released** in the
same repo, same commit):

- `proposals/0005-note-blocks.md` — the `>` note block.
- `proposals/0006-sections.md` — `=` section headers.

No parser implementation source was consulted (no cooklang-rs, no
CookCLI internals, no tree-sitter grammar, no third-party parsers). See
docs/CLEANROOM.md session 21 for the full record.

## 3. The typed Recipe model

Cooklang is semantically richer than prose markup, so it does **not**
converge on the Markdown/Textile `document.Document` node tree. It has
its own typed model in `src/cooklang.zig`, reusing Oliver's
infrastructure (spans, diagnostics, arena ownership, byte borrowing,
`source.Lines`, unicode predicates, allocators/writers).

```
Recipe
  source: source.Source            (borrowed clean body — fences stripped)
  arena: ArenaAllocator            (owns nothing but the block list itself;
                                   text payloads are borrowed slices)
  frontmatter: ?Frontmatter        (raw YAML payload + exact spans, into the
                                   original input)
  metadata: ?frontmatter.Metadata  (parsed view, option on; docs/FRONTMATTER.md)
  blocks: []Block

Frontmatter { raw: []const u8, span: source.Span }

Block = union(enum) { step: Step, section: Section, note: Note }

Section { name: []const u8, name_span, span, blocks: []Block }
Note    { text: []const u8, span }
Step    { parts: []Part, span }

Part = union(enum) {
  text:      []const u8 (borrowed, span),
  ingredient: Ingredient,
  cookware:   Cookware,
  timer:      Timer,
  line_break: void,
}

Ingredient {
  name: []const u8, name_span: Span,
  quantity: ?[]const u8,   // source text inside {} before %; null when absent
  units:    ?[]const u8,   // source text after %; null when absent
  preparation: ?[]const u8, // shorthand ( ... ) after the braces
  is_recipe_reference: bool, // name begins with "./"
  span: Span,               // whole token (marker through closing })
}
Cookware { name, name_span, quantity: ?[]const u8, span }
                            // whole {} content — no %units split (spec:
                            // cookware has no units)
Timer    { name, quantity: ?[]const u8, units: ?[]const u8, span }
```

Design decisions:

- **Quantity is source text, never coerced.** `@thyme{few%sprigs}` keeps
  `"few"`; `#frying pan{two small}` keeps `"two small"`; `@milk{1/2%cup}`
  keeps `"1/2"`. A derived numeric view (`numeric: ?Number` where Number
  is int/decimal/fraction) is exposed **only** for pure numeric forms
  (`2`, `1.5`, `1/2`, mixed `1 1/2`; `01/2` does **not** qualify) so the
  canonical harness and scaling can compare canonically without losing
  the source text. A mixed number's numeric view is its equivalent
  improper fraction; there is no mixed-number emission form.
- **Canonical defaults are applied by the conformance harness, not the
  model.** `@chilli` (no braces) has `quantity: null` in the model; the
  canonical semantics default ingredients to `"some"`, cookware to `1`,
  timers to `""`. The harness maps null per type; the model stays
  faithful to the source.
- **Comments are omitted from the semantic tree** (canonical evidence:
  `-- testing comments` parses to `steps: []`). They are consumed as
  trivia; every semantic node retains exact source spans.
- **Notes and sections are blocks, not steps.** Note text is plain text
  (not scanned for ingredients/cookware/timers — proposal 0005: notes are
  "not part of the cooking steps"). Section titles are plain text
  (proposal 0006: "The text of the section title is not parsed for
  ingredients or cookware"). Steps after a section header belong to that
  section until the next header or EOF; steps before any header are
  top-level.
- **Steps are paragraphs.** Blank-line-separated. Multi-line steps join
  with a single space (canonical `testCommentsAfterIngredients`:
  newline → space); a line ending in `\` produces an explicit
  `line_break` part (current spec "Forced line breaks").
- **Recipe references are a flag on Ingredient**, not a separate node:
  the syntax is the `@` ingredient syntax; the reference-ness is in the
  name shape (`./` prefix, per conventions.md: "paths are relative to the
  root recipe directory, without the .cook extension").

## 4. Grammar decisions and recorded conflicts

Every decision below is a *choice* recorded here, pinned by tests in
src/cooklang.zig and/or fixtures, never an accident.

- **EBNF vs current spec.** The EBNF is explicitly outdated: it lacks
  YAML front matter (its `metadata = ">", ">", ...` is the pre-frontmatter
  form), sections, shorthand preparations, and recipe references. The
  current spec + released proposals (0005, 0006) are authoritative for
  those. Where the EBNF is silent, the corpus and spec govern.
- **Multiword lookahead.** The EBNF's `multiword component = word,
  { text item - "{" }-, "{", ...` is outdated about token-marker
  boundaries: taken literally it makes `@salt and @pepper{1%tsp}` name
  the whole run up to the first `{`, but the current spec page's own
  example — "Add @salt and @ground black pepper{}" — proves `@salt`
  must stay single-word. The chosen rule (pinned by Oliver-owned tests):
  the name region runs to the first touching `{` **but stops early at a
  following token marker (`@`/`#`/`~`)**. Punctuation after the initial
  word is ordinary braced-name text — the pinned EBNF's remainder,
  `text item - "{"`, excludes `{` but not P-category punctuation. So
  `@salt and @pepper{1%tsp}` is two ingredients;
  `@salt, @ground black pepper{2}` keeps `@salt` single-word at the
  following `@`, not at the comma; `@1000 island dressing{ }` keeps the
  whole phrase; and `@caterer's unpaid invoice{1}` is one ingredient
  named `caterer's unpaid invoice` with quantity `1` (issue #209). The
  brace-adjacency rule still applies: a `{` reached across whitespace is
  prose, not a name terminator.
- **Single-word boundary = Unicode whitespace (Zs + TAB), P-category
  punctuation, or a following token marker (`@`/`#`/`~`).** Symbols
  (S categories) are *not* boundaries in general — the corpus's `@🧂`
  (So category) requires this — but the three markers are the explicit
  exception: they can never appear inside a name, so `@a~b{2%kg}` is
  ingredient `a` plus timer `b`{2%kg} rather than a name `a~b` whose
  quantity fell to prose. A new P-only predicate in `src/unicode.zig`
  backs this (deliberately generalized shared primitive; see CLEANROOM
  session 21). A `~~` pair is literal text outright (GFM
  strikethrough territory), so `~~x~~` never mints a timer.
- **Invalid tokens degrade to text, not errors.** `Message me @ example`
  → one text part (corpus: invalid single/multi-word tests are text).
  The marker must be immediately followed by a word character. Nested
  delimiters degrade the same way, silently: a `{` inside a closed
  `{quantity}` makes the whole token literal prose, and a `(` inside a
  closed `(preparation)` leaves the group as trailing text after the
  still-valid ingredient.
- **Block comments** `[- ... -]` may span lines (EBNF). An unclosed `[-`
  with no `-]` to end of input is **literal text** (the construct fails
  to form — the same literal-fallback policy, with the structural warning
  documented in §5). Complete comments are opaque **before** recognizing
  blank-line step boundaries or section/note markers: blank lines and
  marker-looking content inside a comment cannot create blocks. Token
  payloads, line comments, notes, and section titles retain their existing
  opaque/plain-text policies. Comment-close indexing and boundary scanning
  are bounded passes; source spans still cover the original bytes. A `-]`
  landing exactly on a line's content end resumes scanning at the next
  line's first content byte — the terminator is trivia, so the following
  line joins with a space rather than leaking a raw newline into the
  text value (#159).
  **Removal is a pure deletion:** whitespace flanking a `[- -]` is kept
  verbatim, never collapsed — `x [- c -] y` yields the text `x  y` (two
  spaces), and a `-]` at content end can stack the join space onto a
  preserved space before `[-` (`x [- c -]\ny` → `x  y`). This matches
  the `--` line-comment policy below and the `%%` Markdown-comments
  contract (docs/COMMENTS.md §8), which the canonical corpus pins
  (`"  and some text"`). Consumers that join step text into prose —
  ingredient lists, menus, HTML renderings — normalize whitespace
  themselves if they want single spaces (issue #197).
- **Preparations and `%units` are kind-scoped.** The shorthand
  `(preparation)` attaches to ingredients only, and `%` splits the
  quantity only on ingredients and timers — per the spec, preparations
  are ingredient-only and cookware has no units. On other kinds the
  bytes are not consumed by the token: `~eggs{3%minutes}(soft)` is a
  timer followed by the literal text `(soft)`, and `#lid{1%large}`
  keeps `1%large` as its quantity text. Nothing is silently dropped,
  and canonical serialization reproduces the source bytes (#167).
- **Frontmatter** requires both fences: the file's first line must be
  `---` (trailing whitespace/CR allowed) and a later line must be
  exactly `---`. Without a closing fence, the opener is ordinary step
  text (narrowest reading of the spec's "add --- at the beginning of a
  file and --- at the end"). `hello ---` mid-file is not a fence
  (corpus `testMetadataBreak`).
- **Line comments** `--` run to end of line; the space *before* `--`
  remains text (corpus: `"  and some text"` from `" "` + newline-space +
  `"and some text"`).
- **NUL / malformed UTF-8**: bytes are opaque; the P/whitespace
  predicates classify only valid decodable code points, so malformed
  sequences fall through as name/text bytes (Oliver's byte contract;
  NUL is not whitespace/punctuation, so it stays in runs).

## 5. Diagnostics

Malformed input follows the established Oliver frontend philosophy:
where the dialect permits, degradation to text **is** the documented
behavior (corpus-confirmed). Two tiers, both literal-fallback:

- **Corpus-pinned near-misses stay silent.** `@ example{}`, `~ {5}`,
  `~ 5`, `hello ---` mid-file — the corpus proves these are *correct*
  Cooklang text, so they produce no diagnostics at all.
- **Structural malformation warns.** Where the source clearly intends a
  construct that cannot be satisfied, the construct degrades to literal
  text (unchanged parse) **and** a warning diagnostic carries the exact
  location so consumers can surface it:
  - `unclosed-braces` — a `{` with no `}` on the line.
  - `unclosed-preparation` — a `(` immediately after a token's `}` with
    no `)` on the line (the `(` stays text; the token still parses).
  - `unclosed-block-comment` — a `[-` with no `-]` later in the body.
  - `unclosed-frontmatter` — a leading `---` fence never closed (the
    opener stays ordinary step text).

Diagnostics are `severity: warning`, carry 1-based `offset`/`line`/
`column` plus the half-open byte `span`, and are allocated in the
recipe's arena (owned by the result). Resource/API failures (OOM, input
too large) remain Zig errors from the parse entry point, never
diagnostics.

## 6. Public API and CLI

- `oliver.cooklang.parse(allocator, input, options) -> CooklangResult`
  where `CooklangResult { recipe: Recipe, diagnostics: []Diagnostic }`.
  This is an explicit entry point because the result type is a typed
  Recipe, not a `document.Document` — shoehorning it into
  `oliver.parse(..., .markdown/.textile, ...)` would force the recipe
  semantics through an IR that cannot carry them. The existing
  Markdown/Textile API is untouched (source-compatible).
- CLI: `oliver render --from cooklang` renders the recipe through the
  Cooklang HTML policy; `--to xhtml` selects the same policy under the
  XML-compatible profile (the forced line break becomes `<br />`;
  docs/XHTML.md). `--to html4-strict` maps HTML5 elements to HTML 4.01
  `div`/`span` and drops machine-readable `data-*`/`datetime` attributes
  (docs/HTML4-STRICT.md). `oliver serialize --from cooklang` writes the
  canonical `.cook` text (§10).

## 7. HTML rendering policy (Oliver-owned, not Cooklang-conformant)

The Cooklang spec defines recipe semantics, not an HTML vocabulary.
Oliver therefore documents its own deterministic policy in
`src/cooklang_html.zig` — separate from `src/html.zig`'s single entry —
and never claims Cooklang conformance for it. Consumers (e.g. Boris)
may instead consume the `Recipe` IR directly and own layout.

Vocabulary (as implemented; the richer generic policy):

- recipe wrapper: `<article class="recipe">`
- **ingredients index**: `<section class="ingredients">` with
  `<h2>Ingredients</h2>` and one `<li>` per **distinct** ingredient
  (exact, case-sensitive name; first occurrence's quantity, units, and
  preparation; first-appearance order). Each item carries
  `data-quantity`/`data-units` when present, a visible
  `<span class="quantity">200 g</span>`, the name, and an optional
  `<span class="preparation">grated</span>`; recipe references appear
  as `<li class="recipe-ref" data-ref="…">`; cookware and timers are
  not ingredients and never appear. The index is omitted when the
  recipe has no ingredient/reference tokens. It is a deterministic
  summary for generic publication — aggregating quantities or building
  shopping lists is ecosystem logic Oliver deliberately does not own.
- sections: `<section>` with `<h2>Name</h2>` (the `<h2>` is omitted for
  an unnamed section); each section owns its step `<ol>` and notes
- step list: `<ol class="steps">` with `<li>`; a forced line break
  renders `<br>`; a note renders `<aside class="note">`
- ingredient (inline): `<span class="ingredient" data-quantity="…"
  data-units="…">name</span>` — `data-quantity`/`data-units` emitted
  only when present; preparations render `<span
  class="preparation">…</span>` inside their ingredient
- recipe reference: `<span class="recipe-ref"
  data-ref="./sauces/Hollandaise">./sauces/Hollandaise</span>` —
  distinct from a plain ingredient; never resolved
- cookware: `<span class="cookware" …>`
- timer: `<time class="timer" data-quantity="25" data-units="minutes"
  datetime="PT25M">25 minutes</time>` — `datetime` is an ISO-8601
  duration emitted when the quantity is a whole number and the unit is
  a recognized day/hour/minute/second form (singular/plural and common
  abbreviations, case-insensitive); fractional or unknown-unit timers
  keep the `data-quantity`/`data-units` contract without `datetime`.
  Named timers render `eggs (3 minutes)` when braced, else the bare
  name; unnamed timers show the quantity and units
- text: HTML-escaped like Markdown/Textile text
- frontmatter is **not** rendered into HTML (it is data; the Recipe IR
  carries it)

## 8. Conformance wall

- **Canonical corpus**: `tools/cooklang_conformance.zig` runs every test
  in `tests/cooklang/canonical.yaml` (vendored from the pinned commit,
  MIT, provenance in this doc and docs/CLEANROOM.md) through
  `cooklang.parse`, comparing parts and metadata against the canonical
  expectations (YAML numbers compared via the derived numeric view;
  YAML strings via source text; null quantity mapped to the canonical
  default per type). Registered as `zig build cooklang-conformance`;
  with no path argument the vendored corpus is used, and a path may be
  passed to check a freshly fetched copy. The harness also asserts the
  serializer's semantic fixed point over every corpus source (§10), so
  canonical output never drifts from what the canonical tests accept.
- **Owned tests**: 22 parser unit tests in `src/cooklang.zig` and 2
  serializer unit tests in `src/cooklang_serialize.zig` (exact spans
  and model shape, every semantic family, diagnostics, bounded
  behavior, the serialize round-trip fixed point — all running under
  `zig build test`), fixture pairs in `tests/fixtures/cooklang/`
  (input + expected HTML: `cooklang-basic`, `cooklang-sections`,
  `cooklang-frontmatter`, `cooklang-literal`; input + expected
  canonical output: `serialize-basic`, `serialize-literal`), and
  adversarial/resource tests in `tests/fixtures_test.zig` (huge
  delimiter runs, thousands of ingredients, deep preparations, an
  unterminated block comment, many steps/sections, a 100 KB single
  line) proving deterministic output and no pathological rescans.
- **Regression wall**: the CommonMark gate stays 652/652 with 0
  mismatches; the Textile suite stays green; `zig fmt --check` clean.## 9. Explicitly deferred (documented, not built)

All of conventions.md's application features: shopping lists, pantry,
aisles, image discovery, search, meal scheduling, publication, and
filesystem recipe-reference resolution. These are consumer/ecosystem
responsibilities, per §1. (The canonical serializer — §10 — the pure
scaling operation — §11 — the richer generic HTML renderer — §7 — and
the `.menu` convenience view — §12 — were the four stretch goals, now
implemented.)

## 10. Canonical serializer (Oliver-owned, not byte-identical round-trip)

`src/cooklang_serialize.zig` turns a semantic `Recipe` back into valid
`.cook` text: `oliver.cooklang_serialize.serialize(allocator, writer,
&recipe, .{})`, or `oliver serialize --from cooklang` on the CLI. It is
**canonical serialization, not byte-identical source round-tripping**:
parsing normalizes away the source's exact spelling (marker style,
whitespace, `== Name ==` vs `= Name`, comment placement), so the output
is one deterministic valid spelling of the same recipe — not the
original text. A byte-identical round-trip would require a CST/trivia
layer; that is explicitly out of scope, and this distinction is
recorded here and in the module docstring so nobody mistakes canonical
output for the source.

Canonical rules (as implemented):

- Blocks render in order, separated by one blank line, ending with a
  single `\n`; front matter renders first as `---\n` + raw payload +
  `---\n` (the payload passes through — it is data, not parsed —
  modulo the NUL policy below).
- **No raw NUL bytes in the output.** The parser keeps NUL opaque in
  payloads (§4), so every payload write — step text, token fields,
  note text, section titles, front matter — replaces U+0000 with
  U+FFFD on the way out, the same policy the HTML renderers apply at
  their escaping seam (issues #56, #161). The internal reparse checks
  run on the unsanitized text, so the safety fallback still compares
  the model exactly.
- A step renders its parts in order: text verbatim (text values are
  already join-normalized by the parser, so a multi-line step without
  forced breaks normally collapses to one line), tokens in canonical
  form, and a `line_break` part as `\` + `\n`. Before emission, the
  normalized step is reparsed and its semantic parts checked. If joining
  lines or removing comments would activate syntax that was literal
  (for example `@x{\n}` becoming `@x{ }`), that step retains its source
  line/comment boundaries instead. Its typed tokens still use canonical
  forms, including scaled quantities. This is a lexical safety fallback,
  not byte-identical source roundtripping or a new multiline-token grammar.
- Tokens emit braces exactly when the model says they carried them
  (`quantity != null`; the empty-braces form `@x{}` is `quantity = ""`,
  distinct from no braces at all), `%units` only when units are
  non-empty, and the shorthand `(preparation)` follows the closing
  brace verbatim. Recipe references need no special form:
  `is_recipe_reference` is a derived flag, and the name renders as-is.
- Notes render as `> ` plus the text; sections render as `= Name` (the
  `== Name ==` variant normalizes to `= Name`). A section name that
  ends with `=` gets a separated ` =` closer (`= Name =`) — otherwise
  the reparsed name would absorb the trailing run into the name itself.
- No new escaping syntax is introduced. Literal fallback and malformed
  token diagnostics remain line-local and intentional. The serializer
  uses the supplied allocator for temporary step buffers and safety-check
  parses. Unsafe normalization requires the original source and valid
  spans, preserved by parsed and scaled recipes; inconsistent manually
  constructed recipes return `error.UnrepresentableStep` rather than
  indexing invalid spans.

Contract, verified by tests:

- **Semantic fixed point**: `parse(serialize(parse(x)))` is
  semantically identical to `parse(x)` (source spans excepted — they
  are positions in different texts), and `serialize(serialize(x))` is
  byte-identical: serialization is idempotent.
- **Corpus wall**: the conformance harness asserts the fixed point over
  every source in the official 60-test corpus, so canonical output
  never drifts from what the canonical tests accept.
- **Fixture pairs**: `serialize-basic` and `serialize-literal` pin
  canonical output byte-for-byte, including the degraded/literal
  shapes that must round-trip unchanged.
- **Boundary regressions**: line-split ingredient, cookware, and timer
  names/quantities/units/closing braces, preparations, comment barriers,
  sections/frontmatter, LF/CRLF/CR, and scaled tokens assert semantic
  equality and byte idempotence. The deterministic mutation wall also
  serializes reparsed output to check the fixed point.
- **Parser fix carried**: empty front matter (`---\n---`) — the
  zero-payload case — parses correctly (no panic) and round-trips.

### Structured dump: `serialize --json`

`oliver serialize --from cooklang --json` writes the typed `Recipe`
model as one JSON document to stdout instead of canonical `.cook` text
(canonical text stays the default). The JSON mirrors the model exactly
— every block/part carries its `kind` discriminator, its values, and
exact `source.Span`s as half-open byte ranges into the **original
input** (block/part spans are rebased past any front matter, so the
whole document is in one coordinate system) — with nulls emitted as
null and `{ "frontmatter": null, "metadata": null, "blocks": [] }`
for an empty recipe. Sections flatten to header objects (`name`/
`name_span`/`span`) with their blocks following at the top level in
source order, and recipe references (`@./path`) are kept as literal
text with their span (the pane renders text, not tokens). Parsed front
matter metadata serializes as `{ "entries": [...] }` when a consumer
parses with `--frontmatter`; the CLI's serialize command keeps its
canonical behavior otherwise. This is the wire contract consumed by
Solipsist's COMPOSE-3 recipe pane (issue #101); the shape is pinned by
the CLI tests in `src/main.zig`.

## 11. Scaling (pure semantic operation)

`src/cooklang_scale.zig` is two surfaces on one exact-rational grammar:

- **String primitives**, for consumers that store amounts as authored
  text rather than a typed `Recipe`:
  `oliver.cooklang.classifyQuantity(amount)` → `empty` | `scalable` |
  `fixed`; `oliver.cooklang_scale.parseFactor(text)` → an exact
  rational (`error.InvalidScaleFactor` for 0, a 0-denominator, a
  non-scalable form, or a numerator/denominator above u32 — the cap
  that matches `ScaleBy.factor`, so every parsed factor reaches
  `scaleRecipe`); `oliver.cooklang_scale.scaleAmount(allocator,
  amount, factor)` → `{ class, original, scaled }`. The same three
  names are re-exported from `cooklang_scale`.
- **`scaleRecipe`**, the whole-recipe operation:
  `oliver.cooklang_scale.scaleRecipe(allocator, &recipe, by)`, or
  `oliver scale --from cooklang (--factor <num[/den]> | --servings
  <n>)` on the CLI. It calls `scaleAmount` on ingredient quantities
  only. It is pure and deterministic: no filesystem, network, or
  global state; the input recipe is never mutated.

Semantics follow the official conventions' "Scaling and Servings"
section (https://cooklang.org/docs/conventions/; provenance in
docs/CLEANROOM.md session 22). The string surface and mixed numbers
are Oliver-chosen markup semantics (session 28).

Closed classify rules (after trimming ASCII space/tab):

| Class      | Forms                                                                                          |
| ---------- | ---------------------------------------------------------------------------------------------- |
| `empty`    | `""`                                                                                           |
| `scalable` | unsigned integer; `a/b` with `b ≠ 0` (spaces around `/` accepted); decimal `a.b`; mixed `a b/c` |
| `fixed`    | everything else, including `=…`, ranges (`1-2`), words (`some`), `1/0`, leading zeros (`02`)   |

A mixed number is a whole part plus a proper fraction (`num < den`,
`den ≠ 0`), separated by one or more ASCII space/tab (the same trim
set used elsewhere). Leading and trailing space/tab around the whole
are ignored — `parseMixedNumber` trims like `classifyQuantity`, so
`" 1 1/2 "` parses and is scalable. `1 1/2` is scalable; `1 3/2` is
not. A leading `=` is `fixed` even if the rest would parse (`=1`,
`=1/2`).

`scaleAmount`:

- `scalable` → exact rational product, same formatting policy as
  `scaleRecipe` (whole → integer; decimal-family + terminating den →
  decimal; else reduced `num/den`; overflow → leave original). The
  decimal family is read from the source form exactly (never through
  f64 or an i64-capped parse), so the terminating-decimal policy holds
  at any magnitude: a decimal above i64 still emits its exact
  terminating decimal when the reduced denominator is within the
  digit bound.
- `empty` / `fixed` → `scaled` aliases `original`.
- Every result carries `changed`: true only when `scaled` is a fresh
  rewrite. `class == .scalable` alone does not mean a rewrite happened
  — overflow (or a fractional part / mixed `whole × den` beyond u64)
  keeps `scaled` aliasing `original` with `changed == false`, never a
  wrong number.
- `parseFactor` accepts the same scalable forms as amounts, capped at
  u32 on both parts to match `ScaleBy.factor` (`cooklang.Fraction`);
  `scaleAmount` is u64 arithmetic and accepts wider factors when
  constructed directly.

What scales on a `Recipe`, what does not (per the conventions):

- Ingredient quantities scale **linearly** by an exact rational factor.
- **Fixed quantities** — a leading `=` (`@salt{=1%tsp}`) — stay
  byte-for-byte unchanged.
- **Recipe references** (`@./path{2}`) are never touched: their
  quantities are directives for scaling the *referenced* recipe, which
  Oliver does not resolve (consumer concern).
- **Timers and cookware never scale** (cooking times and pan sizes do
  not follow portion size).
- **Non-numeric quantities** (`@salt`, `@x{}`, `@x{two small}`) are
  unchanged — there is nothing numeric to scale.

Two modes (`ScaleBy`): `.factor` multiplies by an exact rational
`num/den`; `.servings` scales to a target serving count, reading the
current count from the frontmatter `servings`/`serves`/`yield` key
(leading number only, per the conventions; default 1 when absent,
zero, or non-numeric). Oliver does not parse YAML — this is a
conservative line-oriented read of the raw payload only. A zero
`num`, a zero `den`, or a zero target is `error.InvalidScaleFactor`
(scaling to nothing is degenerate, and a zero denominator is division
by zero).

Arithmetic and formatting policy:

- Quantities are read as **exact rationals** directly from their source
  text (never through f64), multiplied, and reduced. A whole result
  emits an integer; a non-whole result emits a reduced fraction
  `num/den`, except a **decimal-family source** whose reduced
  denominator has only 2 and 5 factors, which emits the exact
  terminating decimal (bounded at 12 fractional digits). Results whose
  exact representation would overflow 128-bit arithmetic are left
  unchanged. The decimal *parse* is bounds-checked the same way:
  `int·10^k + frac` accumulates with overflow-checked arithmetic, and
  a fraction longer than 38 digits (where 10^k itself exceeds u128) is
  unrepresentable — the amount passes through unchanged, or
  `parseFactor` rejects it with `error.InvalidScaleFactor`; never a
  wrong number, never a panic (#147). Mixed numbers are a canonical
  **input** form; emission stays integer / fraction / terminating
  decimal (no mixed-number output). Examples: `1/2 × 2 = 1`, `1/2 × 3
  = 3/2`, `1.5 × 3 = 4.5`, `1 1/2 × 2 = 3`, `0.1 × 4/3 = 2/15`
  (fraction, since 15 has a 3 factor).
- The frontmatter is passed through raw and unmodified: Oliver does not
  rewrite metadata, and the input recipe is never changed. Re-scaling
  the derived recipe is therefore the caller's responsibility.
- The scaled `Recipe` owns a fresh arena; synthesized quantity text
  lives in it and everything else is a shallow copy, so the input
  recipe (and its source bytes) must outlive the scaled result. Spans
  of synthesized quantities still point at the source quantity region
  (derived recipes are not re-parses).

Verification: unit tests pin the families above (exactness,
servings-mode metadata keys, invalid-factor rejection, sections/notes,
numeric-view recomputation, empty input, the public string API, mixed
numbers), and `scale-basic` / `scale-servings` / `scale-mixed`
fixture pairs pin the canonical scaled output byte-for-byte. The
scaled output is valid `.cook` by construction (the serializer is the
emission path) and re-parses consistently.

## 12. Menu profile (.menu view)

A `.menu` file is, per the conventions' "Menu Files" section, a
**valid Cooklang file** that uses sections for days (or meals) and
recipe references to compose a plan. Oliver therefore has no second
parser: `.menu` content runs through the ordinary Cooklang frontend,
and `src/cooklang_menu.zig` is the explicit convenience layer exposing
the menu *structure* semantically:

    Menu { days: []Day }
    Day  { name, date: ?Date, references: []Reference }
    Reference { path, quantity, units }

`oliver.cooklang_menu.menuView(allocator, &recipe) -> Menu` builds the
view; `writeMenu` renders a deterministic plain-text dump (one line
per day: `Day 1 (2026-03-07): ./breakfast/shakshuka{4%servings}`),
shared by the `oliver menu --from cooklang` CLI and the fixtures. The
dump follows the same text-output policy as the canonical serializer:
payload bytes replace NUL (U+0000) with U+FFFD (#161).

Rules (pinned by tests):

- Every **top-level section is a day**, in order. An ISO date in the
  title is recognized only as a trailing `(YYYY-MM-DD)` group with a
  valid month (1–12) and day (1–31) — `Day 1 (2026-03-07)` splits into
  name "Day 1" + date; any other shape leaves the whole title as the
  name, conservatively.
- A day's **recipe references** are collected in step order, each with
  its path and its scaling directive preserved as source text (`{2}`,
  `{}`, `{4%servings}`). References are never deduplicated (each
  occurrence is a directive) and never resolved — filesystem
  resolution remains a consumer concern.
- Non-section top-level blocks are not part of the menu view (a
  well-formed `.menu` file has none); they stay visible in the Recipe.
- Ownership: the `Menu` owns its day/reference arrays (fresh arena);
  the string payloads borrow the Recipe, which must outlive the view.
- This is a **view**, not a meal-planning application: no shopping
  logic, no date scheduling, no filesystem access. Boris owns those.

Verification: 6 unit tests (day/date extraction, directives,
conservative date parsing, top-level ignores, empty/reference-less
inputs, the conventions example byte-for-byte) and the `menu-basic`
fixture pair (the conventions' own Monday–Wednesday + dated-days
example) pin the view and its text dump.
