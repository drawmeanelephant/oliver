---
title: Documentation
published_at: 2026-08-14T00:00:00Z
summary: "Parse Markdown, Textile and Cooklang in Zig. Get started with the CLI, Zig library or C API."
---

# Oliver documentation

Oliver parses Markdown and Textile into a shared document model. Cooklang
recipes keep their ingredients, quantities and timers as typed data, so you
can scale a recipe before rendering it. All three formats produce HTML or XHTML.

## Try the CLI

[Download Oliver](https://github.com/drawmeanelephant/oliver/releases/tag/builds)
or build it with `zig build`. With `oliver` on your path, try the same heading in two formats.

```sh
printf '# Olive oil\n' | oliver render --from markdown
printf 'h1. Olive oil\n' | oliver render --from textile
```

Both print `<h1>Olive oil</h1>`. See the [CLI examples](https://github.com/drawmeanelephant/oliver#cli)
for recipe scaling and Markdown extensions.

## Start here

- **Embed Oliver** with the [Zig library](https://github.com/drawmeanelephant/oliver#library-use)
  or the [C API](C-ABI.html).
- **Choose a format** using the [capabilities guide](CAPABILITIES.html),
  [Markdown extensions](MARKDOWN-EXTENSIONS.html) or [Cooklang guide](COOKLANG.html).
- **Contribute** after reading the [architecture](ARCHITECTURE.html)
  and [clean-room rules](CLEANROOM.html).

## Conformance status

| wall | status |
| --- | --- |
| CommonMark 0.31.2 corpus | **652/652**, 0 mismatches |
| Cooklang canonical corpus | **60/60** |
| Textile fixture wall | fully green |
| Test suite | [Latest CI run](https://github.com/drawmeanelephant/oliver/actions/workflows/ci.yml) |

Both conformance gates run in CI on every push/PR
(`zig build spec-conformance -- spec.txt --gate` and
`zig build cooklang-conformance`).

## Site map

`nav.json` is the machine-readable manifest — sections,
pages, titles, audiences, and summaries — that any docs renderer can
consume directly. The map below mirrors it.

### Overview

- [Capabilities](CAPABILITIES.html) — what each frontend parses and
  renders today, with conformance status (start here as a user)
- [Architecture](ARCHITECTURE.html) — pipeline, the two document
  families, module map, the boundaries that matter
- [Knap boundary](KNAP.html) — why Knap is not a frontend: it emits
  Markdown, which Oliver already parses
- [Document model](DOCUMENT-MODEL.html) — the shared normalized model and
  its invariants
- [Feature matrix](FEATURE-MATRIX.html) — every implemented feature
  across the dialects, with provenance
- [Tests and fixtures](TESTS.html) — the suites, the conformance walls,
  and the fixture convention
- [XHTML output profile](XHTML.html) — the same IR and semantics under
  an XML-compatible serialization, the fail-closed raw-HTML policy, and
  the well-formedness gate
- [HTML 4.01 Strict output profile](HTML4-STRICT.html) — Strict fragment
  mappings, unsupported content, and the hermetic subset gate
- [CommonMark expectations](COMMONMARK-EXPECTATIONS.html) — the
  classified conformance expectation set behind the 652/652 gate

### Markdown frontend

- [Block parsing](BLOCKS-PARSING.html) · [Leaf blocks](LEAF-BLOCKS.html) ·
  [Fenced code](FENCED-CODE.html) · [HTML blocks](HTML-BLOCKS.html) ·
  [Entities](ENTITIES.html)
- [Emphasis and strong](INLINE-PARSING.html) · [Autolinks](AUTOLINKS.html) ·
  [Raw HTML](RAW-HTML.html) · [Images](IMAGES-PARSING.html) ·
  [Reference images](REFERENCE-IMAGES.html) · [Tables (GFM)](TABLES.html) ·
  [Wikilinks](WIKILINKS.html) · [Callouts](CALLOUTS.html) ·
  [Highlights](HIGHLIGHTS.html) · [Math](MATH.html) ·
  [Comments](COMMENTS.html) · [Embeds](EMBEDS.html) ·
  [Smart typography](SMARTY.html) · [Front matter](FRONTMATTER.html)
- [Obsidian-flavor extensions](OBSIDIAN-EXTENSIONS.html) and the `--obsidian` preset

### Textile frontend

- [Textile parity audit](TEXTILE-PARITY.html) · [Inline code
  contract](TEXTILE-INLINE-CODE.html)

### Cooklang frontend

- [Cooklang design contract](COOKLANG.html) — the typed Recipe model,
  the boundaries, and the serialize / scale / HTML / menu policies

### Process

- [Clean-room rules](CLEANROOM.html) · [Work ledger](WORK-LEDGER.html)

### Publications

- [GitHub Pages publication](github-pages.html) — how this docs tree
  publishes to GitHub Pages: enable the target, the pinned Boris
  toolchain, the `/oliver` project-site shape, the public/evidence
  boundary, and the optional post-deploy audit
- [Publication contracts](contracts/index.html) — the landing page for
  the normative contract set behind the publication pipeline
- Contracts: [model](contracts/publication-model.html) ·
  [profile](contracts/publication-profile.html) ·
  [plan](contracts/publication-plan.html) ·
  [checks](contracts/publication-checks.html) ·
  [claims](contracts/publication-claims.html) ·
  [artifacts](contracts/publication-artifacts.html) ·
  [touches](contracts/publication-touches.html) ·
  [proof pack](contracts/publication-proof-pack.html) ·
  [deployment evidence](contracts/github-pages-deployment-evidence.html)

## Rendering as pages

This tree currently renders and publishes through the GitHub Pages
workflow — see the [GitHub Pages publication](github-pages.html) guide.
`docs/nav.json` remains the single source of navigation truth and is kept
renderer-agnostic: the renderer, or any other docs generator (mdBook,
mkdocs, Docusaurus, or a hand-rolled one), can consume it directly or
transpile it to its own sidebar format. The markdown files are self-contained and
cross-linked, so any static renderer with a markdown engine can serve
them as-is — no repository restructuring is needed to ship pages.
