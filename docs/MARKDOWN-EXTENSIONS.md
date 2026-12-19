---
title: Markdown extensions
---

# Markdown extensions (footnotes, definition lists, heading attributes, strikethrough)

**Status:** implemented — opt-in Markdown dialect extensions  \
**Modules:** `src/markdown.zig` (parse), `src/html.zig` (render), `src/document.zig` (model)  \
**Options:** `oliver.ParseOptions.markdown` (parse) and `oliver.html.RenderOptions` (render); the `oliver render --from markdown` CLI exposes each as a flag (`--footnotes`, `--definition-lists`, `--heading-attributes`, `--strikethrough`, `--wikilinks`, `--callouts`, `--smartypants`, `--task-lists`, `--highlights`, `--math`, `--comments`, `--embeds`, and the render-side `--heading-ids`), all off by default, plus `--frontmatter yaml|toml` on any render frontend

The Markdown frontend is byte-exact CommonMark 0.31.2 by default (the
652/652 conformance corpus is green with default options). The extensions
below are **off by default** and enabled per parse/render call, so no
consumer pays for syntax it did not ask for, and the CommonMark regression
wall stays meaningful.

The four extensions were added for a real consumer (the Boris static-site
compiler) that publishes footnotes, definition lists, explicit heading
anchors, and GFM-style auto heading ids. They are implemented here, in the
markup library, rather than as consumer-side post-processing, so their
behavior is a library contract with fixtures.

---

## 1. Footnotes (`parse: footnotes`)

Pandoc-style footnotes:

```markdown
Hi[^note].

[^note]: The note body.
```

- A reference is `[^label]` where `label` is any non-empty bytes between
  the caret and the closing bracket (spaces allowed, `]` not). A reference
  is recognized **only when the label names a registered definition**;
  undefined references stay literal text.
- A definition line is `[^label]:` at the start of a paragraph line with
  at most three columns of indentation, followed by optional whitespace
  and the note body. A definition may be continued on following lines
  indented 1–3 columns; a deeper indent — 4+ columns, or a tab anywhere in
  the leading whitespace (a tab advances to the next tab stop, past column
  3) — ends the body without invalidating the definition, and the line
  stays ordinary paragraph content. Definitions are extracted from the
  start of each paragraph, exactly like §4.7 link reference definitions,
  and a paragraph consisting only of definitions produces no block.
- Definitions never appear in the body; the renderer (with the `footnotes`
  render option) appends a footnotes section at the end of the document
  containing the **used** definitions in **first-reference order**,
  numbered 1..N:

```html
<p>Hi<sup class="footnote-ref"><a href="#fn-1" id="fnref-1" data-footnote-ref>1</a></sup>.</p>
<section class="footnotes" data-footnotes>
<ol>
<li id="fn-1">
<p>The note body. <a href="#fnref-1" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1" aria-label="Back to reference 1">↩</a></p>
</li>
</ol>
</section>
```

- `oliver render --footnotes` rewrites local `.md`, `.textile`, and `.cook`
  link and image paths to `.html` in notes just as in the body. Queries
  and fragments survive. The library renderer does not rewrite paths.
- Labels match **exactly** (case-sensitive byte equality).
- Render-side numbering is first-reference order, so the numbers follow the
  order the author references the notes, not the order of the definitions.
- References are numbered wherever they render — in body text, in callout
  titles, and inside other footnote definitions (references in definition
  bodies number after the body's references, in the order the definitions
  render in the section). A definition reachable only through another
  definition's body still appears in the section, and every reference id
  gets a matching backref anchor in its definition's body.
- **Repeated references are tracked per reference.** The first reference to
  a footnote is `fnref-N`; the second is `fnref-N-2`, the third
  `fnref-N-3`, and so on, so every reference has a unique id (a duplicate
  `id` would be invalid HTML and break fragment navigation and
  `getElementById`). The footnote body emits **one backref per reference**,
  each pointing at its own reference id — the `data-footnote-backref-idx`
  carries the `N`, `N-2`, `N-3`, … form. Example (three references to one
  note):

```html
<p>The note body. <a href="#fnref-1" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1" aria-label="Back to reference 1">↩</a> <a href="#fnref-1-2" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1-2" aria-label="Back to reference 1-2">↩</a> <a href="#fnref-1-3" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1-3" aria-label="Back to reference 1-3">↩</a></p>
```

**Convention provenance (checked against reference implementations).**
Footnotes are not in CommonMark 0.31.2, and GitHub never added them to the
GFM spec document (announced 2021-09-30), so GFM is the de facto — not
specified — authority. Against the reference implementations, on source:

- **GFM / GitHub** (`micromark-extension-gfm-footnote`, which states it
  "matches github.com"; `dev/lib/html.js`): reference ids are
  `fnref-<label>` for the first call and `fnref-<label>-2`, `-3`, … for
  rereferences — the same `-N` counter this extension uses. Backrefs are
  emitted one per reference, hrefs `#fnref-<label>` / `#fnref-<label>-2`,
  with `aria-label` from its `defaultBackLabel(referenceIndex,
  rereferenceIndex)` template: `Back to reference 1`, `Back to reference
  1-2`, … — byte-identical to the `aria-label`s above. GFM keys the base
  id on the *label* (`fnref-speed`); Oliver keys on the first-reference
  *number* (`fnref-1`). For numeric labels the two coincide; for named
  labels it is internal naming with no spec authority either way.
- **Pandoc** (`src/Text/Pandoc/Writers/HTML.hs`, the `Note` case): ids are
  number-based (`fnref1`, first-reference order) — the same base
  philosophy as `fnref-N`. Pandoc emits the *same* `id="fnref1"` for
  every reference to a note and a single backref, i.e. it has the
  duplicate-id defect this extension deliberately fixes; the same defect
  is reported for Hugo/Goldmark (hugo#9757) and Python-Markdown (#468).
- **Presentation note:** GFM and Pandoc render a visible `↩<sup>2</sup>`
  counter on the second and later backrefs; this extension carries the
  same information in `data-footnote-backref-idx` (`N-2`, `N-3`, …) and
  the `aria-label` instead, with no visible counter.

- The back-reference anchor is appended inside the definition's last
  paragraph; a definition whose last block is not a paragraph gets the
  anchor on its own line before `</li>`.
- The footnotes section renders only when the `footnotes` render option is
  on **and** at least one reference exists.
- **Parse-on + render-off degrades to source bytes (issue #203).** When
  the `footnotes` *parse* extension produced references and definitions
  but the `footnotes` *render* option is off, nothing is silently
  dropped: each `[^label]` reference renders as its literal source form
  `[^label]` (escaped like text), and each extracted definition rejoins
  the output at its source position as a literal `<p>` of its source
  bytes — inside whatever container it was written in. The same literal
  `[^label]` form covers a hand-built document's undefined label.

## 2. Definition lists (`parse: definition_lists`)

Pandoc-style definition lists:

```markdown
Term
: Definition text.
```

- A definition marker is `:` or `~` preceded by at most three columns of
  indentation and followed by a space/tab. The marker line must directly
  follow a term paragraph (no blank line).
- The term is the immediately preceding paragraph. Consecutive
  term/definition pairs without a blank line between them merge into **one**
  `<dl>`.
- A definition's content is the marker-stripped line; following lines
  indented 1–3 columns continue the definition's paragraph (the inline pass
  trims their leading whitespace). A line with four or more columns of
  indentation ends the definition body (it is reprocessed as an indented
  code block).
- A blank line, a block start (heading, fence, thematic break, list, block
  quote, table, HTML block, ...), or end of input ends the list. A
  definition marker with no open term paragraph and no open list is
  ordinary text.
- Within block quotes and list items the marker is matched after container
  markers are stripped (`> Term`, `> : Definition` works).
- Rendering: a single-paragraph definition body renders tight (`<dd>text</dd>`);
  a multi-block body keeps its `<p>` wrappers:

```html
<dl>
<dt>Term</dt>
<dd>Definition text.</dd>
</dl>
```

## 3. Heading attribute lists (`parse: heading_attributes`)

Kramdown/MultiMarkdown-style inline attribute lists on ATX and Setext
headings:

```markdown
## Exit codes {#exit-codes}

### Warning {#warn .important}
```

- The attribute list is the last thing on the heading line, preceded by
  whitespace: `{#id .class}`. `#id` sets the heading's explicit id and
  `.class` its class (first token of each kind wins; values are the raw
  source bytes). Unknown token shapes, an empty `{}`, or a `{...}` that is
  not preceded by whitespace leave the heading unchanged (the `{...}`
  stays literal text).
- The list is consumed: it never appears in the rendered heading text.
- The parse option only affects recognition; the id/class are carried on
  the heading model. See the `heading_ids` render option for how the
  explicit id interacts with auto-generated ids.

## 4. GFM strikethrough (`parse: strikethrough`)

Wraps text in `<del>` when it is surrounded by a matching pair of exactly
**two** tildes, per GFM spec §6.5 "Strikethrough (extension)".

- Only runs of exactly two tildes are delimiters; a single `~` and runs of
  three or more tildes stay literal text (consumed whole, so a three-tilde
  run cannot re-scan as a two-tilde delimiter).
- Flanking follows the CommonMark emphasis rules (`*`-style: opening needs
  left-flanking, closing needs right-flanking), and strikethrough cannot
  span paragraph boundaries. Within a paragraph it may span soft-wrapped
  lines, and it composes with emphasis, links, code spans, and tables.
- `~~` runs keep their own `openers_bottom` row, clamped like the
  emphasis rows whenever a match pops the delimiter stack. Before issue
  #189 the `~` row was never clamped, so a stale bottom could hide a
  later opener: ``*~~* ~~`~~`` left ``~~`~~`` literal and now renders
  ``<em>~~</em> <del>`</del>``.
- `~~` delimiters never interact with `*`/`_` emphasis runs, and the
  block-level definition-list `~` marker is unaffected (definitions require
  a `~` at line start; a two-tilde run never matches).
- Rendered as the document-model `deleted` node (the same node Textile's
  `-x-` produces), so both dialects emit `<del>`.
- Examples: `~~Hi~~ Hello, world!` → `<del>Hi</del> Hello, world!`;
  `~x~` and `~~~x~~~` render literally.
- Fixtures: `tests/fixtures/markdown/ext-strikethrough.md`; unit tests in
  `src/markdown.zig`.

---

## 5. GFM-style heading ids (`render: heading_ids`)

For a heading without an explicit IAL id, Oliver generates a slug from
the heading text. If the slug is empty, Oliver omits the `id` attribute.

1. Lowercase ASCII letters.
2. Keep `a-z 0-9 _ -`; drop everything else (including non-ASCII bytes).
3. Insert a single `-` for whitespace between retained characters.
4. Trim trailing `-` characters. Keep literal leading hyphens so links
   to previously published anchors continue to work.

The slug is computed from the heading's **plain-text content**: text is
entity-decoded, code spans contribute their normalized content, images
their alt, autolinks their label, nested inline containers their text,
breaks become spaces, and raw HTML is skipped. Examples:

| Heading | id |
| --- | --- |
| `## Hello, World!` | `hello-world` |
| `# -A-` | `-a` |
| `# 漢字` | no `id` |
| `## Sub & More` | `sub-more` |
| `## Café résumé` | `caf-rsum` |
| `## Code ` + `` `span` `` + ` here` | `code-span-here` |
| `## **Bold** and *italic*` | `bold-and-italic` |
| `## Exit codes {#exit-codes}` (IAL) | `exit-codes` (explicit wins) |

Byte-wise application means non-ASCII letters are dropped (their base
letters are not recovered), which matches the observed GitHub behavior for
accented headings (`Café résumé` → `caf-rsum`) without a Unicode
normalization table. Duplicate headings keep duplicate ids (no `-1`
suffixes), matching the GFM reference implementation.

---

## 6. Wikilinks (`parse: wikilinks`)

Obsidian-style `[[Page Name]]` and `[[Page Name|Custom Label]]` inline
wikilinks, per the contract in docs/WIKILINKS.md:

- `[[target]]` and `[[target|label]]` parse into a `.wikilink` leaf node
  (source-slice `target`/`label`, the node span covering the whole
  construct), recognized **ahead of link brackets** in the inline
  discovery pass.
- Resolution is a **renderer policy**: by default the target is
  percent-encoded as the href and the visible text is `label orelse
  target`; `html.RenderOptions.wikilink_resolver` (an fn pointer) plus
  `wikilink_resolver_ctx` override both, deterministically.
- The closer is the first unescaped `]]` (greedy); a target may not
  contain `[[`; malformed shapes — unterminated, empty/whitespace
  target, empty label, `[[a|b|c]]` — stay literal with an **atomic
  fallback** (the consumed `[[` is never re-interpreted as link
  brackets). Escaped `\[` never opens a wikilink; a `\]` inside the
  content is raw target bytes, not a closer.
- Opacity: wikilinks are literal inside code spans/blocks, autolinks,
  raw HTML, link destinations/titles, image src/alt/title, link display
  text, and image descriptions (a wikilink inside `[text]` is demoted
  to literal text — no nested `<a>`).
- Example: `[[Page Name|Custom]]` →
  `<a href="Page%20Name">Custom</a>`.
- Fixtures: `tests/fixtures/markdown/wikilink-*.md`; unit tests in
  `src/markdown.zig` and `tests/xhtml_test.zig`.

---

## 7. Callouts (`parse: callouts`)

Obsidian-style `> [!note] Title` callout blockquotes, per the contract
in docs/CALLOUTS.md:

- A leading `[!type]` immediately after the quote marker on a
  blockquote's **first content line** turns the blockquote into a
  semantic callout: the `.block_quote` node gains the payload
  (`callout_type` normalized lowercase, `callout_title` source slice,
  `callout_title_nodes` inline-parsed).
- Rendering replaces the `<blockquote>` element with
  `<div class="callout callout-<type>">` and, when a title is present,
  emits `<div class="callout-title">` first — a deliberate element
  change per the Obsidian/admonition convention (`<div>` is a valid
  XHTML container, gate-verified). Byte-identical `<blockquote>` when
  the payload is absent.
- The type is a non-empty run of ASCII letters/digits/`-`, case-
  insensitive; after the `]` a space/tab (or end of line) is required.
  Unknown types still render as `callout-<type>` boxes.
- The title is inline-parsed (emphasis and wikilinks work in titles);
  the body is the rest of the blockquote through the container stack —
  lists, code, nested containers, and callout-in-callout all work.
- Malformed shapes (`[!note]x`, `[!]`, `[!no close`, a mid-line
  `[!note]`, and any `[!type]` on a non-first line) stay literal.
- Example: `> [!note] Title\n> body` →
  `<div class="callout callout-note">\n<div class="callout-title">Title</div>\n<p>body</p>\n</div>\n`.
- Fixtures: `tests/fixtures/markdown/callout-*.md`; unit tests in
  `src/markdown.zig` and `tests/xhtml_test.zig`.

---

## 8. Smart typography (`parse: smartypants`)

Smart typography — curly quotes by direction, em/en dashes, ellipsis,
the dimension sign, and the parenthesized symbols — in **one shared
implementation** with Textile (`src/typography.zig`), per the contract
in docs/SMARTY.md:

- The Textile character-replacement passes apply verbatim to plain
  `.text` nodes in every Markdown inline scope: paragraphs, ATX/Setext
  headings (heading-id slugs are unaffected — the non-ASCII replacement
  bytes are dropped by `slugify`), list items, GFM table cells, link
  display text, and callout titles/bodies.
- The `{...}` character-macro table stays **Textile-only**: braces in
  CommonMark are ordinary text and never expand.
- Exempt by construction: code spans/blocks, autolinks, raw HTML tags
  (text *between* tags is ordinary text), link destinations/titles,
  image src/alt/title, wikilink targets/labels, and image descriptions
  (they flatten to `alt` from the raw items, before the pass).
- A backslash-escaped `\"` or `\'` renders the literal straight
  character (the escape split exempts the byte).
- Borrow-or-copy: untouched text borrows the source slice; only spans
  containing a replacement allocate an arena copy.
- Example: `"Hello," -- she said...` → `“Hello,” — she said…`.
- Fixtures: `tests/fixtures/markdown/smartypants-*.md`; unit tests in
  `src/markdown.zig` and `tests/xhtml_test.zig`.

## 9. GFM task lists (`parse: task_lists`)

A checkbox run at the start of a list item's first paragraph content
(`[ ]` unchecked, `[x]` / `[X]` checked — each followed by a space/tab)
turns the item into a task item: a `.task_checkbox` leaf becomes the
paragraph's first inline, rendered as a disabled `<input
type="checkbox">`. The rest of the paragraph is the label and scans
normally (emphasis, links, and other extensions work inside it).

- **Recognition is strict** (contract docs/TASK-LISTS.md §2): the
  checkbox must open the item's very first block, sit at the content's
  first bytes, and be followed by whitespace. Mid-content, later-
  paragraph, plain-paragraph, and end-of-content checkboxes stay
  literal — as does everything when the option is off (the corpus is
  untouched).
- Example: `- [x] done` → `<li><input type="checkbox" disabled=""
  checked="" />done</li>`.
- The `<input>` is a void element routed through the render profile
  (XML form under `.xhtml`); the checkbox contributes no plain text.
- Fixtures: `tests/fixtures/markdown/ext-task-lists.md`; tests in
  `src/main.zig` (CLI end-to-end) and `tests/xhtml_test.zig`.

## 10. Highlights (`parse: highlights`)

Obsidian-style `==text==` highlights, per the contract in
docs/HIGHLIGHTS.md:

- A run of **exactly two** `=` is the delimiter; runs of one or
  three-plus stay literal. Flanking follows the CommonMark emphasis
  rules (`==x==` and intraword `a==b==c` match; `== x ==` stays
  literal), and a `==` line under a paragraph is still a Setext h1
  (block structure wins). Content is inline-parsed — emphasis, links,
  wikilinks, and highlights themselves nest inside.
- A leading emoji from Obsidian's six-color table (`==🔴x==`) is
  consumed into `data.highlight.color`; any other emoji stays content.
- The node is a `.highlight` inline container rendered `<mark>` —
  `<mark class="highlight-<color>">` when colored — and mapped to
  `<span class="mark">` under HTML 4.01 Strict (`<mark>` is not in
  HTML 4.01).
- Fixtures: `tests/fixtures/markdown/highlight-*.md`; unit tests in
  `src/markdown.zig` and `tests/xhtml_test.zig`.

## 11. Math (`parse: math`)

TeX math in Obsidian's two shapes plus Pandoc's disambiguation, per the
contract in docs/MATH.md:

- `$…$` inline and `$$…$$` display inside a paragraph, with Pandoc
  `tex_math_dollars` disambiguation: an opening `$` needs a non-space
  on its right; a closing `$` needs a non-space on its left and no
  ASCII digit on its right (`$20,000 and $30,000` stays literal). A
  `$$`-fenced block form (own lines only, blank lines are content)
  mirrors fenced code; a `$$x$$` line is a paragraph, not a block.
- Math joins the first-opener-wins family with code spans, autolinks,
  and raw inline HTML: `` `$x$` `` is a code span, `` $`x`$ `` is math.
  Escapes are inert inside math; emphasis/links cannot form inside it.
- `.math_inline` (inline leaf) and `.math_block` (block leaf) carry
  `data.math` — `tex` (borrow-or-copy, line endings kept as `\n`) and
  `display`. Rendering is `<span class="math inline|display">` /
  `<div class="math display">` with escaped TeX, identical in all three
  profiles. Oliver never typesets.
- Fixtures: `tests/fixtures/markdown/math-*.md`; unit tests in
  `src/markdown.zig` and `tests/xhtml_test.zig`.

## 12. Comments (`parse: comments`)

Obsidian `%%` comments are removed at parse time — no Document node and
no output in any profile (privacy, per docs/COMMENTS.md §4):

- `%%…%%` on one source line is an inline comment, removed before
  delimiter matching (transparent to emphasis: `**a %%x%% b**` is
  `<strong>a  b</strong>`). Markers are runs of exactly two `%`;
  `\%%` escapes, `%%%`+ runs are literal, and a line-leading `%%` with
  no same-line closer opens a block comment instead.
- A block comment runs from its `%%` line through the next `%%` marker
  — the HTML-block condition-2 shape, so it can interrupt a paragraph —
  and the bytes after the closing marker reprocess as a new line of the
  same container (`%% done` renders `done`). It owns lines like fenced
  code, never lazily continues, and an unclosed one hides the rest of
  its container with an `unclosed-comment` warning diagnostic — the
  frontend's first diagnostic.
- Comment-only paragraphs are not emitted; headings and list items keep
  their CommonMark shapes (`# %%x%%` is `<h1></h1>`). Comments
  contribute nothing to image-alt or slug flattening, and a `[^x]`
  inside a comment is not a reference.
- Fixtures: `tests/fixtures/markdown/comments-*.md`; unit tests in
  `src/markdown.zig`.

## 13. Embeds (`parse: embeds`)

Obsidian `![[target]]` / `![[target|alias]]` embeds, per docs/EMBEDS.md:

- The `![[` shape — a `!`-bracket followed by a `[`-bracket — is
  recognized ahead of image matching and shares the wikilink body
  grammar and memos (same trim, `|` split, `]]` greedy closer,
  malformed battery, `[[`-in-target rejection, atomic fallback:
  `![[x]](u)` is the embed plus literal `(u)`).
- `embeds` and `wikilinks` are independent flags: `[[x]]` stays literal
  without `wikilinks`, `![[x]]` stays literal without `embeds`.
- The `.embed` leaf carries `data.embed { target, label }` — trimmed
  source slices, opaque bytes (`#Heading`, `^block`, `#frag`, and the
  `|100x145` image-size convention all ride along verbatim). Target
  resolution is the consumer's job — Oliver never touches the
  filesystem.
- Default render is the deterministic
  `<span class="embed" data-embed-target="…">` placeholder (Strict
  omits the `data-*`, like footnotes); `html.RenderOptions.`
  `embed_resolver` overrides with `.link`, `.image` (optional
  width/height), or `.text` outputs, all escaped under the standard
  policies.
- Embeds demote to literal inside link text and image descriptions.
- Fixtures: `tests/fixtures/markdown/embed-*.md`; unit tests in
  `src/markdown.zig` and `tests/xhtml_test.zig`.

---

## Interaction and precedence

- Extensions compose: a heading with an IAL id renders that id even when
  `heading_ids` is on; footnotes may appear inside definition bodies; link
  reference definitions and footnote definitions can lead the same
  paragraph (footnote definitions are tried first); a `[[x]]` wikilink
  wins over the `[x]` shortcut reference, and a heading containing a
  wikilink slugs on the wikilink's label (or target); a `[!type]` on a
  blockquote's first content line turns it into a callout, and a `[[x]]`
  in the callout title or body is a normal inline; smartypants applies
  to plain text in every scope, with wikilink payloads exempt.
- Fenced code, code spans, HTML blocks, and raw HTML are opaque to all
  twelve extensions (a `[^x]:` line inside a fence is code, not a
  definition; a `[!note]` line inside a fence is code, not a callout; a
  `~~` pair inside a code span or fence is literal; a `[[x]]` inside a
  code span or autolink is literal; quotes and dashes inside a code
  span or fence never typograph).
- In GFM table cells an unescaped `|` is a cell separator (GFM §4.10), so
  a pipe-label wikilink inside a cell needs `\|` (docs/WIKILINKS.md §7).
- Fixtures: `tests/fixtures/markdown/ext-*.md`, `wikilink-*.md`,
  `callout-*.md`, `smartypants-*.md`, `highlight-*.md`, `math-*.md`, `comments-*.md`, `embed-*.md`,
  and the cross-extension `cross-*.md` composition pairs (parsed with
  all extensions enabled)
  plus unit tests in `src/markdown.zig` and `src/html.zig`.
