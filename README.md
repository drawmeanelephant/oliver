# Oliver

[![CI](https://github.com/drawmeanelephant/oliver/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/drawmeanelephant/oliver/actions/workflows/ci.yml)
[![Documentation](https://github.com/drawmeanelephant/oliver/actions/workflows/github-pages.yml/badge.svg?branch=main)](https://drawmeanelephant.github.io/oliver/)
[![License: MIT](https://img.shields.io/badge/license-MIT-8c2323)](LICENSE)

**Parse Markdown, Textile and Cooklang in Zig.** Render HTML or XHTML,
inspect a typed document, or scale a recipe without losing its units.
Use Oliver as a freestanding Zig library, call it through the stable C ABI,
or pipe text through the CLI.

[Documentation](https://drawmeanelephant.github.io/oliver/) ·
[Download CLI](https://github.com/drawmeanelephant/oliver/releases/tag/builds) ·
[Zig API](#library-use) · [C example](examples/c_example.c) ·
[Contributing](CONTRIBUTING.md)

## Try it

With [Oliver on your path](#prebuilt-binaries), try the same heading in two formats.

```sh
printf '# Olive oil\n' | oliver render --from markdown
printf 'h1. Olive oil\n' | oliver render --from textile
```

Both print `<h1>Olive oil</h1>`. Markdown and Textile share a document
model and renderer. Cooklang has a separate recipe model that lets you
work directly with ingredients, cookware and timers.

```sh
printf '%s\n' 'Add @oil{2%tbsp}.' | oliver scale --from cooklang --factor 3
```

The scaled recipe reads `Add @oil{6%tbsp}.`

## Format support

| Input | What you can do | Coverage |
| --- | --- | --- |
| [Markdown](docs/MARKDOWN-EXTENSIONS.md) | Render CommonMark and pipe tables. Opt into footnotes, task lists, wikilinks, callouts, smart typography and more. | CommonMark 0.31.2 · **652/652** byte-exact |
| [Textile](docs/TEXTILE-PARITY.md) | Use phrase modifiers, attributes, footnotes, images, tables with spans and raw passthrough. | [Textile fixtures](docs/TESTS.md) |
| [Cooklang](docs/COOKLANG.md) | Scale quantities with exact fractions, serialize recipes, export JSON and build menu views. | Canonical corpus · **60/60** |

See [capabilities](docs/CAPABILITIES.md) and the [feature matrix](docs/FEATURE-MATRIX.md)
for details. The library has no filesystem access or global state. Your
application handles templates, file resolution and publishing.

## Building and testing

Requires Zig 0.16.0 or 0.17.0 — both are exercised in CI (the
[`minimum_zig_version`](build.zig.zon) floor is 0.16.0, the oldest
verified toolchain).

```bash
zig build test                                  # all test suites
zig build                                       # library + CLI into zig-out/
zig build cooklang-conformance                  # vendored Cooklang corpus
curl -fsSL https://spec.commonmark.org/0.31.2/spec.txt -o spec.txt
zig build spec-conformance -- spec.txt --gate
```

The spec harness verifies the official corpus by SHA-256 and classifies every
example in a reviewed manifest; `--gate` turns the full corpus into a
regression wall ([docs/TESTS.md](docs/TESTS.md)).

## Library use

Keep the input bytes alive until `result.deinit()`. Oliver owns the document
arena and streams output to the writer you supply.

```zig
const std = @import("std");
const oliver = @import("oliver");

var result = try oliver.parse(allocator, source_bytes, .markdown, .{});
defer result.deinit();

var aw = std.Io.Writer.Allocating.init(allocator);
defer aw.deinit();
try oliver.html.render(allocator, &aw.writer, &result.document, .{});
```

Pass `.{ .profile = .xhtml }` as the last argument for XHTML.

Cooklang uses its own entry points (`oliver.cooklang.parse`,
`cooklang_html.render`, `cooklang_serialize.serialize`, `cooklang_scale`,
`cooklang_menu`) — see [docs/COOKLANG.md](docs/COOKLANG.md).

A stable C ABI (`include/oliver.h`, explicit error codes, caller frees via
`oliver_free`) supports embedding from any FFI language:
[docs/C-ABI.md](docs/C-ABI.md). A self-checking consumer runs via
`zig build c-example-run`.

## CLI

A thin stdin/stdout adapter — all semantics live in the library.

```bash
oliver render --from markdown < document.md
oliver render --from textile  < document.textile
oliver render --from cooklang < recipe.cook
oliver render --from markdown --wikilinks --callouts --smartypants < document.md
oliver scale --from cooklang --servings 4 < recipe.cook
oliver serialize --from cooklang < recipe.cook   # canonical .cook (--json for typed model)
```

`--to xhtml` produces XML-compatible fragments; `--to html4-strict` emits
HTML 4.01 Strict fragments with explicit limitations
([docs/HTML4-STRICT.md](docs/HTML4-STRICT.md)). Run `oliver render --help`
for the full flag set.

All stdin-consuming commands (`render`, `serialize`, `scale`, `menu`, `meta`)
accept `--max-input-bytes <n>`: an inclusive decimal-byte ceiling, default
**64 MiB (67108864 bytes)**. Input at the ceiling passes; excess input exits
1 with `InputTooLarge` on stderr and no stdout. `0` permits only empty input.
The ceiling counts raw bytes before parsing, not total parser or output memory.
The shared check in `src/input.zig` uses no hosted services.

All output writes and flushes are checked. A failed stdout or stderr stream
exits nonzero with a diagnostic naming the stream and operation. Diagnostics
normally go to stderr; if stderr fails, the error message goes to stdout.

## Prebuilt binaries

A rolling `builds` release carries ReleaseSafe, statically linked CLI binaries
for Linux/macOS (x86_64, aarch64) and Windows (x86_64), rebuilt and
smoke-tested natively on every push to `main`:

```text
https://github.com/drawmeanelephant/oliver/releases/download/builds/oliver-<os>-<arch>
```

`sha256sums.txt` verifies assets; each binary embeds its source commit
(`oliver --version` prints it) so pinned downloads can be asserted.

## Project

Read the [documentation](https://drawmeanelephant.github.io/oliver/),
[architecture](docs/ARCHITECTURE.md) and [clean-room rules](docs/CLEANROOM.md)
before adding syntax. [Report bugs](https://github.com/drawmeanelephant/oliver/issues/new/choose)
with a small input and the output you expected. [Report security issues privately](SECURITY.md).

Oliver takes its name from the Weimaraner of Dean Allen, who created Textile
and photographed his dog daily at [Textism](http://textism.com/oliver/daily/about.html).
Oliver is distributed under the [MIT license](LICENSE).
