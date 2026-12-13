//! Provisional CLI: a thin adapter over the library for shell integration.
//!
//!     oliver render    --from markdown [--to html|xhtml|html4-strict] < document.md
//!     oliver render    --from textile  [--to html|xhtml|html4-strict] < document.textile
//!     oliver render    --from cooklang [--to html|xhtml|html4-strict] < recipe.cook
//!     oliver serialize --from cooklang < recipe.cook > canonical.cook
//!     oliver serialize --from cooklang --json < recipe.cook  # typed model dump
//!     oliver scale --from cooklang --factor 2 < recipe.cook > doubled.cook
//!     oliver scale --from cooklang --factor 3/2 < recipe.cook
//!     oliver scale --from cooklang --servings 4 < recipe.cook
//!     oliver menu --from cooklang < plan.menu   # day/meal text dump
//!     oliver meta --from <markdown|textile|cooklang> --format json < file > meta.json
//!
//! All parser and renderer semantics live in the library; this file only
//! handles arguments and stdio. It uses the Zig 0.17 `std.process.Init`
//! entry point for a ready allocator and `Io` instance.

const std = @import("std");
const oliver = @import("oliver");
const meta = @import("meta.zig");
const wrap = @import("wrap.zig");
const rewrite = @import("rewrite.zig");
const plan = @import("plan.zig");
const manifest = @import("manifest.zig");
const input_limit = @import("input.zig");

comptime {
    // Force analysis so `zig build test` runs `src/meta.zig`,
    // `src/wrap.zig`, `src/rewrite.zig`, `src/plan.zig`, and
    // `src/manifest.zig` tests via the CLI test binary
    // (like `src/oliver.zig` forces cooklang modules).
    _ = meta;
    _ = wrap;
    _ = rewrite;
    _ = plan;
    _ = manifest;
}

// Injected by build.zig: the package version and the source commit SHA
// (CI passes -Dcommit=$GITHUB_SHA). `oliver --version` prints them so a
// downloaded binary can prove which commit it was built from.
const build_options = @import("build_options");

/// The CLI operation, selected by the subcommand token. Exactly one is
/// required; `parseArgs` rejects a missing, duplicated, or conflicting
/// subcommand (issue #57).
pub const Command = enum {
    render,
    serialize,
    scale,
    menu,
    meta,
    wrap,
    plan,
    manifest,
};

/// The full command-line configuration, decided by `parseArgs`. `command`
/// selects the operation; `dialect`/`cooklang` name the input frontend;
/// `factor`/`servings` configure scaling; `profile` selects the renderer
/// serialization (`html` by default, `xhtml` with `--to xhtml`).
pub const RunConfig = struct {
    command: Command,
    /// Inclusive raw stdin byte budget for every stdin-consuming command.
    max_input_bytes: usize = input_limit.default_max_input_bytes,
    dialect: ?oliver.Dialect = null,
    cooklang: bool = false,
    factor_num: ?u32 = null,
    factor_den: ?u32 = null,
    servings_target: ?u32 = null,
    profile: oliver.OutputProfile = .html,
    /// Markdown extension surface (`render --from markdown` only; all off
    /// by default). `parseArgs` scopes them to the Markdown frontend;
    /// `markdownParseOptions` / `renderOptionsFor` thread them into
    /// `markdown.Options` and the footnotes / heading-ids render options
    /// (docs/MARKDOWN-EXTENSIONS.md).
    footnotes: bool = false,
    definition_lists: bool = false,
    heading_attributes: bool = false,
    strikethrough: bool = false,
    wikilinks: bool = false,
    callouts: bool = false,
    smartypants: bool = false,
    heading_ids: bool = false,
    task_lists: bool = false,
    highlights: bool = false,
    math: bool = false,
    comments: bool = false,
    embeds: bool = false,
    /// Front matter mode (`render` with any frontend; null = default
    /// off). Shared by all three frontends (docs/FRONTMATTER.md §3).
    frontmatter: ?oliver.frontmatter.Option = null,
    /// Raw-HTML policy (`render` with any frontend; docs/RAW-HTML.md §3):
    /// how Markdown raw-HTML leaves and Textile `pre.` verbatim content
    /// are emitted. Render-only, like `--to`.
    raw_html: oliver.html.RawHtmlPolicy = .allowed,
    /// Diagnostics side-channel (`render --diagnostics json`): serialize
    /// the parse diagnostics to stderr as a JSON array so stdout stays
    /// pure HTML. Render-only, like `--to`.
    diagnostics: bool = false,
    /// Serialize output format (`serialize --json`): dump the typed
    /// Recipe model as a JSON document instead of canonical .cook text.
    /// Serialize-only, like `--to` is render-only.
    json: bool = false,
    /// Meta output format (`meta --format json`): required, only `json`
    /// (keeps the wire extensible). Meta-only, like `json` is
    /// serialize-only.
    meta_format: bool = false,
    /// Wrap command paths: template, meta-json, assets-root, body.
    /// All four are required for `wrap`; unused by other commands.
    wrap_template: ?[]const u8 = null,
    wrap_meta_json: ?[]const u8 = null,
    wrap_assets_root: ?[]const u8 = null,
    wrap_body: ?[]const u8 = null,
    /// Plan command paths (13-col TSV). All required for `plan`.
    plan_content_dir: ?[]const u8 = null,
    plan_output_dir: ?[]const u8 = null,
    plan_template_dir: ?[]const u8 = null,
    plan_meta_dir: ?[]const u8 = null,
    plan_default_template: ?[]const u8 = null,
    plan_oliver_bin: ?[]const u8 = null,
    plan_root_dir: ?[]const u8 = null,
    plan_dry_run: ?[]const u8 = null,
    plan_verbose: ?[]const u8 = null,
    /// Manifest command.
    manifest_path: ?[]const u8 = null,
    manifest_add: ?[]const u8 = null,
    manifest_verify: bool = false,
};

/// Parses the argument vector (excluding the program name) into a
/// `RunConfig`. Returns `error.Usage` for any unknown flag, invalid value,
/// missing or duplicated subcommand, or flag that does not belong to the
/// selected command (`--to` is render-only; `--factor`/`--servings` are
/// scale-only), and `error.Help` for `--help`/`-h` (help is a requested
/// outcome, not an error). Pure: no allocator, no I/O, so it is
/// unit-tested directly.
pub fn parseArgs(args: []const []const u8) error{ Usage, Help, Version }!RunConfig {
    var command: ?Command = null;
    var max_input_bytes: usize = input_limit.default_max_input_bytes;
    var saw_max_input_bytes = false;
    var dialect: ?oliver.Dialect = null;
    var cooklang = false;
    var factor_num: ?u32 = null;
    var factor_den: ?u32 = null;
    var servings_target: ?u32 = null;
    var profile: oliver.OutputProfile = .html;
    var footnotes = false;
    var definition_lists = false;
    var heading_attributes = false;
    var strikethrough = false;
    var wikilinks = false;
    var callouts = false;
    var smartypants = false;
    var heading_ids = false;
    var task_lists = false;
    var highlights = false;
    var math = false;
    var comments = false;
    var embeds = false;
    var frontmatter: ?oliver.frontmatter.Option = null;
    var raw_html: oliver.html.RawHtmlPolicy = .allowed;
    var diagnostics = false;
    var json = false;
    var meta_format = false;
    var saw_to = false;
    var saw_from = false;
    var saw_frontmatter = false;
    var saw_raw_html = false;
    var saw_diagnostics = false;
    var saw_factor = false;
    var saw_servings = false;
    var saw_format = false;
    var wrap_template: ?[]const u8 = null;
    var wrap_meta_json: ?[]const u8 = null;
    var wrap_assets_root: ?[]const u8 = null;
    var wrap_body: ?[]const u8 = null;
    var saw_wrap_template = false;
    var saw_wrap_meta_json = false;
    var saw_wrap_assets_root = false;
    var saw_wrap_body = false;
    var plan_content_dir: ?[]const u8 = null;
    var plan_output_dir: ?[]const u8 = null;
    var plan_template_dir: ?[]const u8 = null;
    var plan_meta_dir: ?[]const u8 = null;
    var plan_default_template: ?[]const u8 = null;
    var plan_oliver_bin: ?[]const u8 = null;
    var plan_root_dir: ?[]const u8 = null;
    var plan_dry_run: ?[]const u8 = null;
    var plan_verbose: ?[]const u8 = null;
    var saw_plan_content_dir = false;
    var saw_plan_output_dir = false;
    var saw_plan_template_dir = false;
    var saw_plan_meta_dir = false;
    var saw_plan_default_template = false;
    var saw_plan_oliver_bin = false;
    var saw_plan_root_dir = false;
    var saw_plan_dry_run = false;
    var saw_plan_verbose = false;
    var manifest_path: ?[]const u8 = null;
    var manifest_add: ?[]const u8 = null;
    var manifest_verify = false;
    var saw_manifest = false;
    var saw_manifest_add = false;
    var saw_manifest_verify = false;

    var index: usize = 0;
    while (index < args.len) : (index += 1) {
        const arg = args[index];
        if (std.mem.eql(u8, arg, "render")) {
            if (command != null) return error.Usage;
            command = .render;
        } else if (std.mem.eql(u8, arg, "serialize")) {
            if (command != null) return error.Usage;
            command = .serialize;
        } else if (std.mem.eql(u8, arg, "scale")) {
            if (command != null) return error.Usage;
            command = .scale;
        } else if (std.mem.eql(u8, arg, "menu")) {
            if (command != null) return error.Usage;
            command = .menu;
        } else if (std.mem.eql(u8, arg, "meta")) {
            if (command != null) return error.Usage;
            command = .meta;
        } else if (std.mem.eql(u8, arg, "wrap")) {
            if (command != null) return error.Usage;
            command = .wrap;
        } else if (std.mem.eql(u8, arg, "plan")) {
            if (command != null) return error.Usage;
            command = .plan;
        } else if (std.mem.eql(u8, arg, "manifest")) {
            if (command != null) return error.Usage;
            command = .manifest;
        } else if (std.mem.eql(u8, arg, "--max-input-bytes")) {
            if (saw_max_input_bytes or index + 1 >= args.len) return error.Usage;
            saw_max_input_bytes = true;
            index += 1;
            const value = args[index];
            if (value.len == 0) return error.Usage;
            for (value) |byte| {
                if (!std.ascii.isDigit(byte)) return error.Usage;
            }
            max_input_bytes = std.fmt.parseInt(usize, value, 10) catch return error.Usage;
        } else if (std.mem.eql(u8, arg, "--from")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            // A second `--from` would contradict the first (e.g. both
            // `markdown` and `cooklang`), so reject duplicates instead
            // of silently letting the last one win.
            if (saw_from) return error.Usage;
            saw_from = true;
            const value = args[index];
            if (std.mem.eql(u8, value, "markdown")) {
                dialect = .markdown;
            } else if (std.mem.eql(u8, value, "textile")) {
                dialect = .textile;
            } else if (std.mem.eql(u8, value, "cooklang")) {
                cooklang = true;
            } else return error.Usage;
        } else if (std.mem.eql(u8, arg, "--to")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            // A second `--to` would contradict the first; reject
            // duplicates like every other value flag.
            if (saw_to) return error.Usage;
            saw_to = true;
            const value = args[index];
            if (std.mem.eql(u8, value, "html")) {
                profile = .html;
            } else if (std.mem.eql(u8, value, "xhtml")) {
                profile = .xhtml;
            } else if (std.mem.eql(u8, value, "html4-strict")) {
                profile = .html4_strict;
            } else return error.Usage;
        } else if (std.mem.eql(u8, arg, "--raw-html")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            // A second `--raw-html` would contradict the first; reject
            // duplicates like the other value flags.
            if (saw_raw_html) return error.Usage;
            saw_raw_html = true;
            const value = args[index];
            if (std.mem.eql(u8, value, "allowed")) {
                raw_html = .allowed;
            } else if (std.mem.eql(u8, value, "escaped")) {
                raw_html = .escaped;
            } else if (std.mem.eql(u8, value, "rejected")) {
                raw_html = .rejected;
            } else return error.Usage;
        } else if (std.mem.eql(u8, arg, "--factor")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            // A second `--factor` would contradict the first; reject
            // duplicates like `--from`/`--to`/`--frontmatter`.
            if (saw_factor) return error.Usage;
            saw_factor = true;
            const value = args[index];
            // The library's parseFactor owns the grammar: the same
            // scalable forms as amounts (integer, a/b, decimal, mixed
            // `1 1/2`; spaces around the slash accepted) and the u32 cap
            // that matches ScaleBy.factor. Zero numerators and zero
            // denominators are rejected by parseFactor itself
            // (docs/COOKLANG.md §11); InvalidScaleFactor maps to a usage
            // error.
            const f = oliver.cooklang_scale.parseFactor(value) catch return error.Usage;
            factor_num = @intCast(f.num);
            factor_den = @intCast(f.den);
        } else if (std.mem.eql(u8, arg, "--servings")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            // Duplicate servings contradict each other; reject them like
            // every other value flag.
            if (saw_servings) return error.Usage;
            saw_servings = true;
            const value = args[index];
            servings_target = std.fmt.parseUnsigned(u32, value, 10) catch return error.Usage;
            if (servings_target.? == 0) return error.Usage;
        } else if (std.mem.eql(u8, arg, "--wikilinks")) {
            wikilinks = true;
        } else if (std.mem.eql(u8, arg, "--callouts")) {
            callouts = true;
        } else if (std.mem.eql(u8, arg, "--smartypants")) {
            smartypants = true;
        } else if (std.mem.eql(u8, arg, "--footnotes")) {
            footnotes = true;
        } else if (std.mem.eql(u8, arg, "--definition-lists")) {
            definition_lists = true;
        } else if (std.mem.eql(u8, arg, "--heading-attributes")) {
            heading_attributes = true;
        } else if (std.mem.eql(u8, arg, "--strikethrough")) {
            strikethrough = true;
        } else if (std.mem.eql(u8, arg, "--heading-ids")) {
            heading_ids = true;
        } else if (std.mem.eql(u8, arg, "--task-lists")) {
            task_lists = true;
        } else if (std.mem.eql(u8, arg, "--highlights")) {
            highlights = true;
        } else if (std.mem.eql(u8, arg, "--math")) {
            math = true;
        } else if (std.mem.eql(u8, arg, "--comments")) {
            comments = true;
        } else if (std.mem.eql(u8, arg, "--embeds")) {
            embeds = true;
        } else if (std.mem.eql(u8, arg, "--obsidian")) {
            // The Obsidian preset (docs/OBSIDIAN-EXTENSIONS.md §4):
            // expands to the individual extension flags — not
            // smartypants, definition-lists, or heading-attributes.
            footnotes = true;
            strikethrough = true;
            wikilinks = true;
            callouts = true;
            task_lists = true;
            highlights = true;
            math = true;
            comments = true;
            embeds = true;
        } else if (std.mem.eql(u8, arg, "--frontmatter")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            // A second `--frontmatter` would contradict the first (like
            // a second `--from`), so reject duplicates.
            if (saw_frontmatter) return error.Usage;
            saw_frontmatter = true;
            const value = args[index];
            if (std.mem.eql(u8, value, "yaml")) {
                frontmatter = .yaml;
            } else if (std.mem.eql(u8, value, "toml")) {
                frontmatter = .toml;
            } else return error.Usage;
        } else if (std.mem.eql(u8, arg, "--diagnostics")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            // A second `--diagnostics` would contradict the first; reject
            // duplicates like the other value flags. Only `json` is
            // currently a valid value; the format is the wire contract.
            if (saw_diagnostics) return error.Usage;
            saw_diagnostics = true;
            if (!std.mem.eql(u8, args[index], "json")) return error.Usage;
            diagnostics = true;
        } else if (std.mem.eql(u8, arg, "--json")) {
            // A second `--json` would contradict the first; reject
            // duplicates like the other flags (the --from rule).
            if (json) return error.Usage;
            json = true;
        } else if (std.mem.eql(u8, arg, "--format")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_format) return error.Usage;
            saw_format = true;
            if (!std.mem.eql(u8, args[index], "json")) return error.Usage;
            meta_format = true;
        } else if (std.mem.eql(u8, arg, "--template")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_wrap_template) return error.Usage;
            saw_wrap_template = true;
            wrap_template = args[index];
        } else if (std.mem.eql(u8, arg, "--meta-json")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_wrap_meta_json) return error.Usage;
            saw_wrap_meta_json = true;
            wrap_meta_json = args[index];
        } else if (std.mem.eql(u8, arg, "--assets-root")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_wrap_assets_root) return error.Usage;
            saw_wrap_assets_root = true;
            wrap_assets_root = args[index];
        } else if (std.mem.eql(u8, arg, "--body")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_wrap_body) return error.Usage;
            saw_wrap_body = true;
            wrap_body = args[index];
        } else if (std.mem.eql(u8, arg, "--content-dir")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_content_dir) return error.Usage;
            saw_plan_content_dir = true;
            plan_content_dir = args[index];
        } else if (std.mem.eql(u8, arg, "--output-dir")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_output_dir) return error.Usage;
            saw_plan_output_dir = true;
            plan_output_dir = args[index];
        } else if (std.mem.eql(u8, arg, "--template-dir")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_template_dir) return error.Usage;
            saw_plan_template_dir = true;
            plan_template_dir = args[index];
        } else if (std.mem.eql(u8, arg, "--meta-dir")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_meta_dir) return error.Usage;
            saw_plan_meta_dir = true;
            plan_meta_dir = args[index];
        } else if (std.mem.eql(u8, arg, "--default-template")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_default_template) return error.Usage;
            saw_plan_default_template = true;
            plan_default_template = args[index];
        } else if (std.mem.eql(u8, arg, "--oliver-bin")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_oliver_bin) return error.Usage;
            saw_plan_oliver_bin = true;
            plan_oliver_bin = args[index];
        } else if (std.mem.eql(u8, arg, "--root-dir")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_root_dir) return error.Usage;
            saw_plan_root_dir = true;
            plan_root_dir = args[index];
        } else if (std.mem.eql(u8, arg, "--dry-run")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_dry_run) return error.Usage;
            saw_plan_dry_run = true;
            const v = args[index];
            if (!std.mem.eql(u8, v, "true") and !std.mem.eql(u8, v, "false")) return error.Usage;
            plan_dry_run = v;
        } else if (std.mem.eql(u8, arg, "--verbose")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_plan_verbose) return error.Usage;
            saw_plan_verbose = true;
            const v = args[index];
            if (!std.mem.eql(u8, v, "true") and !std.mem.eql(u8, v, "false")) return error.Usage;
            plan_verbose = v;
        } else if (std.mem.eql(u8, arg, "--manifest")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_manifest) return error.Usage;
            saw_manifest = true;
            manifest_path = args[index];
        } else if (std.mem.eql(u8, arg, "--add")) {
            if (index + 1 >= args.len) return error.Usage;
            index += 1;
            if (saw_manifest_add) return error.Usage;
            saw_manifest_add = true;
            manifest_add = args[index];
        } else if (std.mem.eql(u8, arg, "--verify")) {
            if (saw_manifest_verify) return error.Usage;
            saw_manifest_verify = true;
            manifest_verify = true;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return error.Help;
        } else if (std.mem.eql(u8, arg, "--version")) {
            return error.Version;
        } else return error.Usage;
    }

    // Exactly one subcommand names the operation, and every command
    // needs an input frontend — except `wrap`/`plan`/`manifest`, which
    // are filesystem operations, not frontends.
    const cmd = command orelse return error.Usage;
    if (saw_max_input_bytes and (cmd == .wrap or cmd == .plan or cmd == .manifest)) return error.Usage;
    if (cmd != .wrap and cmd != .plan and cmd != .manifest) {
        if (!cooklang and dialect == null) return error.Usage;
    }
    // Flags must belong to the command they are given with: `--to`
    // selects the renderer profile (render only), `--factor` /
    // `--servings` configure scaling (scale only), serialize/scale/menu
    // are Cooklang capabilities only, the Markdown extension flags are
    // Markdown-frontend options, and `--frontmatter` is a render
    // option shared by every frontend.
    const ext_flags = footnotes or definition_lists or heading_attributes or
        strikethrough or wikilinks or callouts or smartypants or heading_ids or
        task_lists or highlights or math or comments or embeds;
    // The filesystem commands own closed flag sets; a wrap/plan/manifest
    // flag given to any other command is a usage error, the same as a
    // render flag on a filesystem command.
    const wrap_flags = saw_wrap_template or saw_wrap_meta_json or saw_wrap_assets_root or saw_wrap_body;
    const plan_flags = saw_plan_content_dir or saw_plan_output_dir or saw_plan_template_dir or saw_plan_meta_dir or
        saw_plan_default_template or saw_plan_oliver_bin or saw_plan_root_dir or saw_plan_dry_run or saw_plan_verbose;
    const manifest_flags = saw_manifest or saw_manifest_add or saw_manifest_verify;
    switch (cmd) {
        .render => {
            if (factor_num != null or servings_target != null or json or meta_format) return error.Usage;
            if (saw_format) return error.Usage;
            if (wrap_flags or plan_flags or manifest_flags) return error.Usage;
            // The Markdown extensions cannot apply to Textile or
            // Cooklang; rejecting them keeps the strict scoping rule.
            if (ext_flags and dialect != .markdown) return error.Usage;
        },
        .serialize => {
            if (!cooklang or saw_to or saw_raw_html or factor_num != null or servings_target != null or
                ext_flags or frontmatter != null or saw_diagnostics or meta_format) return error.Usage;
            if (saw_format) return error.Usage;
            if (wrap_flags or plan_flags or manifest_flags) return error.Usage;
        },
        .menu => {
            if (!cooklang or saw_to or saw_raw_html or factor_num != null or servings_target != null or
                ext_flags or frontmatter != null or saw_diagnostics or json or meta_format) return error.Usage;
            if (saw_format) return error.Usage;
            if (wrap_flags or plan_flags or manifest_flags) return error.Usage;
        },
        .scale => {
            if (!cooklang or saw_to or saw_raw_html or ext_flags or frontmatter != null or saw_diagnostics or json or meta_format) return error.Usage;
            if (saw_format) return error.Usage;
            if (wrap_flags or plan_flags or manifest_flags) return error.Usage;
            // Scaling needs exactly one mode: factor or servings.
            if ((factor_num == null) == (servings_target == null)) return error.Usage;
        },
        .meta => {
            if (saw_to or saw_raw_html or factor_num != null or servings_target != null or
                ext_flags or frontmatter != null or saw_diagnostics or json) return error.Usage;
            if (wrap_flags or plan_flags or manifest_flags) return error.Usage;
            // Meta requires --from (any frontend) and --format json.
            if (!meta_format) return error.Usage;
        },
        .wrap => {
            // Wrap has its own flag set: --template, --meta-json,
            // --assets-root, --body (all required). No other flags.
            if (saw_from or saw_to or saw_raw_html or saw_frontmatter or
                saw_diagnostics or saw_format or json or meta_format or
                factor_num != null or servings_target != null or ext_flags) return error.Usage;
            if (plan_flags or manifest_flags) return error.Usage;
            if (!saw_wrap_template or !saw_wrap_meta_json or !saw_wrap_assets_root or !saw_wrap_body) return error.Usage;
        },
        .plan => {
            // Plan has its own flag set: 9 required flags. No other flags.
            if (saw_from or saw_to or saw_raw_html or saw_frontmatter or
                saw_diagnostics or saw_format or json or meta_format or
                factor_num != null or servings_target != null or ext_flags) return error.Usage;
            if (wrap_flags or manifest_flags) return error.Usage;
            if (!saw_plan_content_dir or !saw_plan_output_dir or !saw_plan_template_dir or !saw_plan_meta_dir or
                !saw_plan_default_template or !saw_plan_oliver_bin or !saw_plan_root_dir or !saw_plan_dry_run or !saw_plan_verbose) return error.Usage;
        },
        .manifest => {
            // Manifest: --manifest required, exactly one of --add or --verify.
            if (saw_from or saw_to or saw_raw_html or saw_frontmatter or
                saw_diagnostics or saw_format or json or meta_format or
                factor_num != null or servings_target != null or ext_flags) return error.Usage;
            if (wrap_flags or plan_flags) return error.Usage;
            if (!saw_manifest) return error.Usage;
            if ((saw_manifest_add and saw_manifest_verify) or (!saw_manifest_add and !saw_manifest_verify)) return error.Usage;
        },
    }
    return .{
        .command = cmd,
        .max_input_bytes = max_input_bytes,
        .dialect = dialect,
        .cooklang = cooklang,
        .factor_num = factor_num,
        .factor_den = factor_den,
        .servings_target = servings_target,
        .profile = profile,
        .footnotes = footnotes,
        .definition_lists = definition_lists,
        .heading_attributes = heading_attributes,
        .strikethrough = strikethrough,
        .wikilinks = wikilinks,
        .callouts = callouts,
        .smartypants = smartypants,
        .heading_ids = heading_ids,
        .task_lists = task_lists,
        .highlights = highlights,
        .math = math,
        .comments = comments,
        .embeds = embeds,
        .frontmatter = frontmatter,
        .raw_html = raw_html,
        .diagnostics = diagnostics,
        .json = json,
        .meta_format = meta_format,
        .wrap_template = wrap_template,
        .wrap_meta_json = wrap_meta_json,
        .wrap_assets_root = wrap_assets_root,
        .wrap_body = wrap_body,
        .plan_content_dir = plan_content_dir,
        .plan_output_dir = plan_output_dir,
        .plan_template_dir = plan_template_dir,
        .plan_meta_dir = plan_meta_dir,
        .plan_default_template = plan_default_template,
        .plan_oliver_bin = plan_oliver_bin,
        .plan_root_dir = plan_root_dir,
        .plan_dry_run = plan_dry_run,
        .plan_verbose = plan_verbose,
        .manifest_path = manifest_path,
        .manifest_add = manifest_add,
        .manifest_verify = manifest_verify,
    };
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;

    var it = try init.minimal.args.iterateAllocator(gpa);
    defer it.deinit();
    _ = it.next(); // program name
    var args = std.ArrayList([]const u8).empty;
    defer args.deinit(gpa);
    while (it.next()) |arg| try args.append(gpa, arg);

    var in_buf: [8192]u8 = undefined;
    var in_reader = std.Io.File.stdin().reader(init.io, &in_buf);
    var out_buf: [4096]u8 = undefined;
    var out_writer = std.Io.File.stdout().writer(init.io, &out_buf);
    var err_buf: [4096]u8 = undefined;
    var err_writer = std.Io.File.stderr().writer(init.io, &err_buf);
    return runCli(gpa, init.io, args.items, &in_reader.interface, .{
        .stdout = &out_writer.interface,
        .stderr = &err_writer.interface,
    });
}

const Output = struct {
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,

    const Stream = enum { stdout, stderr };
    const Error = error{
        StdoutWriteFailed,
        StderrWriteFailed,
        StdoutFlushFailed,
        StderrFlushFailed,
    };

    fn writer(self: Output, stream: Stream) *std.Io.Writer {
        return switch (stream) {
            .stdout => self.stdout,
            .stderr => self.stderr,
        };
    }

    fn writeError(stream: Stream) Error {
        return switch (stream) {
            .stdout => error.StdoutWriteFailed,
            .stderr => error.StderrWriteFailed,
        };
    }

    fn writeAll(self: Output, stream: Stream, bytes: []const u8) Error!void {
        self.writer(stream).writeAll(bytes) catch return writeError(stream);
    }

    fn print(self: Output, stream: Stream, comptime fmt: []const u8, args: anytype) Error!void {
        self.writer(stream).print(fmt, args) catch return writeError(stream);
    }

    fn flush(self: Output) Error!void {
        self.stdout.flush() catch return error.StdoutFlushFailed;
        self.stderr.flush() catch return error.StderrFlushFailed;
    }

    fn failure(self: Output, err: Error) u8 {
        const stream: Stream = switch (err) {
            error.StdoutWriteFailed, error.StdoutFlushFailed => .stdout,
            error.StderrWriteFailed, error.StderrFlushFailed => .stderr,
        };
        const operation = switch (err) {
            error.StdoutWriteFailed, error.StderrWriteFailed => "write",
            error.StdoutFlushFailed, error.StderrFlushFailed => "flush",
        };
        // Do not retry the failed stream. If stderr failed, stdout is the
        // only place left for a diagnostic. If both fail, still exit 1.
        const diagnostic = self.writer(if (stream == .stdout) .stderr else .stdout);
        diagnostic.print("oliver: {s} {s} failed: WriteFailed\n", .{ @tagName(stream), operation }) catch return 1;
        diagnostic.flush() catch return 1;
        return 1;
    }
};

/// The shipped argument/dispatch/flush path, with injectable stdio for tests.
fn runCli(
    gpa: std.mem.Allocator,
    io: std.Io,
    args: []const []const u8,
    input: *std.Io.Reader,
    output: Output,
) !u8 {
    const code = dispatch(gpa, io, args, input, output) catch |err| switch (err) {
        error.StdoutWriteFailed,
        error.StderrWriteFailed,
        error.StdoutFlushFailed,
        error.StderrFlushFailed,
        => return output.failure(@errorCast(err)),
        else => return err,
    };
    output.flush() catch |err| return output.failure(err);
    return code;
}

fn dispatch(
    gpa: std.mem.Allocator,
    io: std.Io,
    args: []const []const u8,
    in_reader: *std.Io.Reader,
    output: Output,
) !u8 {
    // `--help`/`-h` is a requested outcome: print usage and exit 0.
    // Anything else that `parseArgs` rejects is a real usage error and
    // exits 1 with the same text on stderr.
    const cfg = parseArgs(args) catch |err| switch (err) {
        error.Help => {
            try printUsage(output);
            return 0;
        },
        // `--version` is a requested outcome like `--help`: print the
        // version and the embedded source commit, then exit 0.
        error.Version => {
            try version(output);
            return 0;
        },
        error.Usage => {
            try printUsage(output);
            return 1;
        },
    };
    const profile = cfg.profile;

    // `oliver wrap` reads three files (template, meta-json, body) from
    // disk and writes the resolved template to stdout. It does not use
    // stdin.
    if (cfg.command == .wrap) {
        return wrapDispatch(gpa, io, cfg, output);
    }

    // `oliver plan` walks the content tree and emits the 13-col batch TSV
    // to stdout. It does not use stdin.
    if (cfg.command == .plan) {
        return planDispatch(gpa, io, cfg, output);
    }

    // `oliver manifest` appends to or verifies the manifest file. It does
    // not use stdin.
    if (cfg.command == .manifest) {
        return manifestDispatch(gpa, io, cfg, output);
    }

    // `oliver meta` is filesystem-free and dialect-agnostic at the wire
    // level (YAML-only for S1, 7-string JSON). It bypasses the dialect
    // dispatch so `meta` works uniformly for markdown/textile/cooklang.

    // Bound raw stdin bytes before appending each chunk. The shared helper
    // has no hosted I/O dependency, so guest adapters can use the same check.
    var input_buffer = std.ArrayList(u8).empty;
    defer input_buffer.deinit(gpa);
    var buf: [8192]u8 = undefined;
    while (true) {
        const n = try in_reader.readSliceShort(&buf);
        if (n == 0) break;
        input_limit.append(gpa, &input_buffer, buf[0..n], cfg.max_input_bytes) catch |err| switch (err) {
            error.InputTooLarge => {
                try output.print(.stderr, "oliver: InputTooLarge (stdin exceeds --max-input-bytes={d})\n", .{cfg.max_input_bytes});
                return 1;
            },
            else => return err,
        };
    }
    const input = input_buffer.items;

    // `meta` bypasses the dialect dispatch — it always projects the same
    // YAML frontmatter shape regardless of --from (markdown/textile/cooklang).
    if (cfg.command == .meta) {
        const json = meta.extractJson(gpa, input) catch |err| {
            try output.print(.stderr, "oliver: meta failed: {s}\n", .{@errorName(err)});
            return 1;
        };
        defer gpa.free(json);
        try output.writeAll(.stdout, json);
        return 0;
    }

    if (cfg.cooklang) {
        var result = oliver.cooklang.parse(gpa, input, cooklangParseOptions(cfg)) catch |err| {
            try output.print(.stderr, "oliver: {s}\n", .{@errorName(err)});
            return 1;
        };
        defer result.deinit();
        switch (cfg.command) {
            .serialize => {
                if (cfg.json) {
                    const json = recipeJson(gpa, &result.recipe) catch |err| {
                        try output.print(.stderr, "oliver: serialize failed: {s}\n", .{@errorName(err)});
                        return 1;
                    };
                    defer gpa.free(json);
                    try output.writeAll(.stdout, json);
                } else {
                    oliver.cooklang_serialize.serialize(gpa, output.stdout, &result.recipe, .{}) catch |err| {
                        if (err == error.WriteFailed) return error.StdoutWriteFailed;
                        try output.print(.stderr, "oliver: serialize failed: {s}\n", .{@errorName(err)});
                        return 1;
                    };
                }
            },
            .scale => {
                const scaled = scaleWith(gpa, input, cfg) catch |err| {
                    try output.print(.stderr, "oliver: scale failed: {s}\n", .{@errorName(err)});
                    return 1;
                };
                defer gpa.free(scaled);
                try output.writeAll(.stdout, scaled);
            },
            .menu => {
                var m = oliver.cooklang_menu.menuView(gpa, &result.recipe) catch |err| {
                    try output.print(.stderr, "oliver: menu view failed: {s}\n", .{@errorName(err)});
                    return 1;
                };
                defer m.deinit();
                oliver.cooklang_menu.writeMenu(output.stdout, &m) catch |err| {
                    if (err == error.WriteFailed) return error.StdoutWriteFailed;
                    try output.print(.stderr, "oliver: menu dump failed: {s}\n", .{@errorName(err)});
                    return 1;
                };
            },
            .render => {
                if (cfg.diagnostics) {
                    const json = try diagnosticsJson(gpa, result.diagnostics);
                    defer gpa.free(json);
                    try output.writeAll(.stderr, json);
                }
                oliver.cooklang_html.render(gpa, output.stdout, &result.recipe, .{ .profile = profile }) catch |err| {
                    if (err == error.WriteFailed) return error.StdoutWriteFailed;
                    try output.print(.stderr, "oliver: render failed: {s}\n", .{@errorName(err)});
                    return 1;
                };
            },
            .meta, .wrap, .plan, .manifest => unreachable,
        }
    } else {
        const outcome = renderWithDiag(gpa, cfg, input) catch |err| {
            try output.print(.stderr, "oliver: {s}\n", .{@errorName(err)});
            if (err == error.RawHtmlNotXmlWellFormed) {
                try output.print(
                    .stderr,
                    "oliver: --to xhtml rejects raw HTML that cannot be guaranteed well-formed XML\n" ++
                        "(docs/XHTML.md section 5): remove or escape the raw HTML, or render with --to html.\n",
                    .{},
                );
            }
            if (err == error.RawHtmlNotHtml4Strict) {
                try output.print(.stderr, "oliver: --to html4-strict rejects verbatim HTML; use --raw-html escaped or --to html (docs/HTML4-STRICT.md).\n", .{});
            }
            if (err == error.OrderedListStartNotHtml4Strict) {
                try output.print(.stderr, "oliver: --to html4-strict cannot preserve an ordered list starting other than 1 (docs/HTML4-STRICT.md).\n", .{});
            }
            if (err == error.InvalidHtml4StrictId) {
                try output.print(.stderr, "oliver: --to html4-strict requires HTML 4.01-compatible id values (docs/HTML4-STRICT.md).\n", .{});
            }
            if (err == error.DuplicateHtml4StrictId) {
                try output.print(.stderr, "oliver: --to html4-strict requires unique id values (docs/HTML4-STRICT.md).\n", .{});
            }
            if (err == error.EmptyTableNotHtml4Strict) {
                try output.print(.stderr, "oliver: --to html4-strict requires at least one table row (docs/HTML4-STRICT.md).\n", .{});
            }
            if (err == error.RawHtmlRejected) {
                try output.print(
                    .stderr,
                    "oliver: --raw-html rejected refuses raw HTML (docs/RAW-HTML.md section 3):\n" ++
                        "render with --raw-html allowed or --raw-html escaped instead.\n",
                    .{},
                );
            }
            return 1;
        };
        defer gpa.free(outcome.html);
        if (outcome.diagnostics_json) |json| {
            defer gpa.free(json);
            try output.writeAll(.stderr, json);
        }
        try output.writeAll(.stdout, outcome.html);
    }
    return 0;
}

// ---------------------------------------------------------------------------
// The render path, shared by `main` and the CLI tests so the tested path
// is the shipped path.
// ---------------------------------------------------------------------------

/// The Markdown/Textile parse options selected by the extension flags in
/// `cfg` (scoped to the render command by `parseArgs`).
fn markdownParseOptions(cfg: RunConfig) oliver.ParseOptions {
    var opts = oliver.ParseOptions{};
    opts.markdown = .{
        .footnotes = cfg.footnotes,
        .definition_lists = cfg.definition_lists,
        .heading_attributes = cfg.heading_attributes,
        .strikethrough = cfg.strikethrough,
        .wikilinks = cfg.wikilinks,
        .callouts = cfg.callouts,
        .smartypants = cfg.smartypants,
        .task_lists = cfg.task_lists,
        .highlights = cfg.highlights,
        .math = cfg.math,
        .comments = cfg.comments,
        .embeds = cfg.embeds,
    };
    if (cfg.frontmatter) |fm| opts.frontmatter = fm;
    return opts;
}

/// The Cooklang parse options selected by `cfg` (front matter only; the
/// Markdown extensions do not apply to Cooklang).
fn cooklangParseOptions(cfg: RunConfig) oliver.cooklang.ParseOptions {
    var opts = oliver.cooklang.ParseOptions{};
    if (cfg.frontmatter) |fm| opts.frontmatter = fm;
    return opts;
}

/// The renderer options for the extension flags in `cfg`. The footnotes
/// extension has a render side: references and the `<section>` emit only
/// when this option is on (docs/MARKDOWN-EXTENSIONS.md).
fn renderOptionsFor(cfg: RunConfig) oliver.html.RenderOptions {
    return .{
        .profile = cfg.profile,
        .footnotes = cfg.footnotes,
        .heading_ids = cfg.heading_ids,
        .raw_html = cfg.raw_html,
    };
}

/// The render outcome: HTML plus the diagnostics JSON side-channel
/// (null when `--diagnostics` is off). The JSON is built while the parse
/// result is alive — diagnostics borrow the document's arena — and the
/// caller writes it to stderr.
const RenderOutcome = struct {
    html: []u8,
    diagnostics_json: ?[]u8 = null,
};

/// The wire shape of one diagnostic, mirroring `diagnostic.Diagnostic`.
/// The consumer parses exactly this (docs/issues/oliver-diagnostics-cli.md
/// in Solipsist).
const DiagnosticJson = struct {
    severity: []const u8,
    code: []const u8,
    offset: u32,
    line: u32,
    column: u32,
    span: oliver.source.Span,
    message: []const u8,
};

/// Serializes diagnostics as a JSON array (always valid JSON — `[]` when
/// empty). Written to stderr by `--diagnostics json`.
fn diagnosticsJson(a: std.mem.Allocator, diags: []const oliver.diagnostic.Diagnostic) ![]u8 {
    const items = try a.alloc(DiagnosticJson, diags.len);
    defer a.free(items);
    for (diags, 0..) |d, i| {
        items[i] = .{
            .severity = @tagName(d.severity),
            .code = d.code,
            .offset = d.offset,
            .line = d.line,
            .column = d.column,
            .span = d.span,
            .message = d.message,
        };
    }
    return std.json.Stringify.valueAlloc(a, items, .{});
}

// ---------------------------------------------------------------------------
// The `serialize --json` typed-model dump (issue #101).
// ---------------------------------------------------------------------------

/// The wire shape of the typed Recipe model — the COMPOSE-3 contract the
/// Solipsist compose pane decodes. Every value mirrors `cooklang.Recipe`
/// exactly (spans included, nulls emitted as null), with two deliberate
/// flattenings pinned by the issue's contract:
/// - Blocks carry a `kind` discriminator; sections emit only their header
///   (`name`/`name_span`/`span`) and their blocks follow at the top level
///   in source order, so the pane renders one linear sequence.
/// - Recipe references (`@./path`) have no typed part in the contract;
///   the token is kept as literal text with its span (the pane renders
///   text, not tokens).
const RecipeJson = struct {
    frontmatter: ?FrontmatterJson,
    metadata: ?oliver.frontmatter.Metadata,
    blocks: []BlockJson,
};

const FrontmatterJson = struct {
    raw: []const u8,
    span: oliver.source.Span,
};

const BlockJson = union(enum) {
    step: StepJson,
    section: SectionJson,
    note: NoteJson,

    pub fn jsonStringify(self: BlockJson, out: anytype) !void {
        switch (self) {
            .step => |s| try out.write(s),
            .section => |s| try out.write(s),
            .note => |n| try out.write(n),
        }
    }
};

const StepJson = struct {
    kind: []const u8 = "step",
    span: oliver.source.Span,
    parts: []PartJson,
};

const SectionJson = struct {
    kind: []const u8 = "section",
    name: []const u8,
    name_span: oliver.source.Span,
    span: oliver.source.Span,
};

const NoteJson = struct {
    kind: []const u8 = "note",
    text: []const u8,
    span: oliver.source.Span,
};

const PartJson = union(enum) {
    text: TextJson,
    ingredient: IngredientJson,
    cookware: CookwareJson,
    timer: TimerJson,
    line_break: LineBreakJson,

    pub fn jsonStringify(self: PartJson, out: anytype) !void {
        switch (self) {
            .text => |t| try out.write(t),
            .ingredient => |ig| try out.write(ig),
            .cookware => |cw| try out.write(cw),
            .timer => |tm| try out.write(tm),
            .line_break => |lb| try out.write(lb),
        }
    }
};

const TextJson = struct {
    kind: []const u8 = "text",
    text: []const u8,
    span: oliver.source.Span,
};

const IngredientJson = struct {
    kind: []const u8 = "ingredient",
    name: []const u8,
    name_span: oliver.source.Span,
    quantity: ?[]const u8,
    quantity_span: oliver.source.Span,
    units: ?[]const u8,
    units_span: oliver.source.Span,
    preparation: ?[]const u8,
    span: oliver.source.Span,
};

const CookwareJson = struct {
    kind: []const u8 = "cookware",
    name: []const u8,
    name_span: oliver.source.Span,
    quantity: ?[]const u8,
    quantity_span: oliver.source.Span,
    span: oliver.source.Span,
};

const TimerJson = struct {
    kind: []const u8 = "timer",
    name: []const u8,
    name_span: oliver.source.Span,
    quantity: ?[]const u8,
    quantity_span: oliver.source.Span,
    units: ?[]const u8,
    units_span: oliver.source.Span,
    span: oliver.source.Span,
};

const LineBreakJson = struct {
    kind: []const u8 = "line_break",
    span: oliver.source.Span,
};

/// Serializes the typed Recipe model as a JSON document (always valid
/// JSON — the empty recipe is `{"frontmatter":null,"metadata":null,
/// "blocks":[]}`). The wire types borrow the recipe (and its arena), so
/// the caller must keep the parse result alive while the JSON is built.
/// Returns owned bytes; the caller frees with the same allocator.
fn recipeJson(a: std.mem.Allocator, recipe: *const oliver.cooklang.Recipe) ![]u8 {
    // Block/part spans are relative to the front matter-stripped body the
    // parser rebound `recipe.source` to; rebase them into the original
    // input so every span in the document is in one coordinate system
    // (the pane holds the original bytes). `recipe.frontmatter.span` is
    // already input-relative, and the body starts exactly at its end.
    const body_offset: u32 = if (recipe.frontmatter) |fm| fm.span.end else 0;

    var blocks = std.ArrayList(BlockJson).empty;
    defer blocks.deinit(a);
    // One owned parts slice per step; the wire types only need to live
    // through Stringify, so they are freed as soon as the JSON is built.
    var owned_parts = std.ArrayList([]PartJson).empty;
    defer {
        for (owned_parts.items) |p| a.free(p);
        owned_parts.deinit(a);
    }
    try appendBlocksJson(a, &blocks, &owned_parts, recipe.blocks, body_offset, recipe.source.bytes);

    const doc = RecipeJson{
        .frontmatter = if (recipe.frontmatter) |fm| .{ .raw = fm.raw, .span = fm.span } else null,
        .metadata = recipe.metadata,
        .blocks = try blocks.toOwnedSlice(a),
    };
    defer a.free(doc.blocks);
    return std.json.Stringify.valueAlloc(a, doc, .{});
}

/// Appends `blocks` as JSON blocks, recursing through sections: a section
/// emits its header object and then its blocks continue at the same level
/// (the contract's flat, source-ordered sequence). `offset` is the body
/// start in input coordinates; `bytes` is the body for literal slices.
/// Each step's parts slice is recorded in `owned_parts` so the caller can
/// free it once the JSON document is materialized.
fn appendBlocksJson(
    a: std.mem.Allocator,
    out: *std.ArrayList(BlockJson),
    owned_parts: *std.ArrayList([]PartJson),
    blocks: []const oliver.cooklang.Block,
    offset: u32,
    bytes: []const u8,
) !void {
    for (blocks) |block| {
        switch (block) {
            .step => |step| {
                var parts = std.ArrayList(PartJson).empty;
                defer parts.deinit(a);
                for (step.parts) |part| {
                    switch (part) {
                        .text => |t| try parts.append(a, .{ .text = .{
                            .text = t.text,
                            .span = shifted(t.span, offset),
                        } }),
                        .line_break => |lb| try parts.append(a, .{ .line_break = .{ .span = shifted(lb, offset) } }),
                        .ingredient => |ig| {
                            if (ig.is_recipe_reference) {
                                // The contract has no recipe-reference
                                // kind: the pane renders the token as
                                // literal text (issue #101).
                                try parts.append(a, .{ .text = .{
                                    .text = bytes[ig.span.start..ig.span.end],
                                    .span = shifted(ig.span, offset),
                                } });
                            } else {
                                try parts.append(a, .{ .ingredient = .{
                                    .name = ig.name,
                                    .name_span = shifted(ig.name_span, offset),
                                    .quantity = ig.quantity,
                                    .quantity_span = shifted(ig.quantity_span, offset),
                                    .units = ig.units,
                                    .units_span = shifted(ig.units_span, offset),
                                    .preparation = ig.preparation,
                                    .span = shifted(ig.span, offset),
                                } });
                            }
                        },
                        .cookware => |cw| try parts.append(a, .{ .cookware = .{
                            .name = cw.name,
                            .name_span = shifted(cw.name_span, offset),
                            .quantity = cw.quantity,
                            .quantity_span = shifted(cw.quantity_span, offset),
                            .span = shifted(cw.span, offset),
                        } }),
                        .timer => |tm| try parts.append(a, .{ .timer = .{
                            .name = tm.name,
                            .name_span = shifted(tm.name_span, offset),
                            .quantity = tm.quantity,
                            .quantity_span = shifted(tm.quantity_span, offset),
                            .units = tm.units,
                            .units_span = shifted(tm.units_span, offset),
                            .span = shifted(tm.span, offset),
                        } }),
                    }
                }
                const parts_slice = try parts.toOwnedSlice(a);
                try owned_parts.append(a, parts_slice);
                try out.append(a, .{ .step = .{
                    .span = shifted(step.span, offset),
                    .parts = parts_slice,
                } });
            },
            .section => |sec| {
                try out.append(a, .{ .section = .{
                    .name = sec.name,
                    .name_span = shifted(sec.name_span, offset),
                    .span = shifted(sec.span, offset),
                } });
                try appendBlocksJson(a, out, owned_parts, sec.blocks, offset, bytes);
            },
            .note => |note| try out.append(a, .{ .note = .{
                .text = note.text,
                .span = shifted(note.span, offset),
            } }),
        }
    }
}

/// Rebased into the original input coordinate system (`offset` is the
/// body start). The parser's spans are body-relative, so every span gets
/// the body offset added; the bound `input.len <= maxInt(u32)` keeps the
/// addition overflow-free.
fn shifted(span: oliver.source.Span, offset: u32) oliver.source.Span {
    return .{ .start = span.start + offset, .end = span.end + offset };
}

/// Renders a Markdown/Textile document with the extension options from
/// `cfg`. Returns the owned HTML bytes; the caller frees with the same
/// allocator. Diagnostics are serialized when `cfg.diagnostics` is set.
fn renderWithDiag(a: std.mem.Allocator, cfg: RunConfig, input: []const u8) !RenderOutcome {
    var result = try oliver.parse(a, input, cfg.dialect.?, markdownParseOptions(cfg));
    defer result.deinit();
    // Phase 6 S3: native link rewriting (.md/.textile/.cook → .html) at AST
    // level, between parse and render. Deterministic, arena-owned, and
    // profile-agnostic — covers both `html` and `xhtml` (`--to xhtml`).
    // Only `.link.href` and `.image.src` leaves are rewritten;
    // `html_block`/`raw_html` are left verbatim (fail-closed).
    try rewrite.rewriteDocument(&result.document);
    const json = if (cfg.diagnostics) try diagnosticsJson(a, result.diagnostics) else null;
    var aw = std.Io.Writer.Allocating.init(a);
    defer aw.deinit();
    try oliver.html.render(a, &aw.writer, &result.document, renderOptionsFor(cfg));
    var out = aw.toArrayList();
    return .{ .html = try out.toOwnedSlice(a), .diagnostics_json = json };
}

/// Test-facing wrapper: renders and returns only the HTML (diagnostics
/// never requested by the tests that call this).
fn renderWith(a: std.mem.Allocator, cfg: RunConfig, input: []const u8) ![]u8 {
    const outcome = try renderWithDiag(a, cfg, input);
    defer if (outcome.diagnostics_json) |json| a.free(json);
    return outcome.html;
}

/// Scales a Cooklang recipe with the `--factor` / `--servings` mode from
/// `cfg` (scoped to the scale command by `parseArgs`) and serializes the
/// result. Returns the owned canonical `.cook` bytes; the caller frees
/// with the same allocator.
fn scaleWith(a: std.mem.Allocator, input: []const u8, cfg: RunConfig) ![]u8 {
    var result = try oliver.cooklang.parse(a, input, cooklangParseOptions(cfg));
    defer result.deinit();
    const by: oliver.cooklang_scale.ScaleBy = if (cfg.factor_num) |n|
        .{ .factor = .{ .num = n, .den = cfg.factor_den orelse 1 } }
    else
        .{ .servings = cfg.servings_target.? };
    var scaled = try oliver.cooklang_scale.scaleRecipe(a, &result.recipe, by);
    defer scaled.deinit();
    var aw = std.Io.Writer.Allocating.init(a);
    defer aw.deinit();
    try oliver.cooklang_serialize.serialize(a, &aw.writer, &scaled, .{});
    var out = aw.toArrayList();
    return out.toOwnedSlice(a);
}

fn printUsage(output: Output) Output.Error!void {
    try output.print(.stderr,
        \\usage: oliver render --from <markdown|textile|cooklang> [--to <html|xhtml>]
        \\       oliver serialize --from cooklang [--json]
        \\       oliver scale --from cooklang (--factor <scalable> | --servings <n>)
        \\       oliver menu --from cooklang
        \\       oliver meta --from <markdown|textile|cooklang> --format json
        \\       oliver wrap --template <file> --meta-json <json> --assets-root <prefix> --body <file>
        \\       oliver plan --content-dir <dir> --output-dir <dir> --template-dir <dir> --meta-dir <dir> --default-template <file> --oliver-bin <bin> --root-dir <dir> --dry-run <bool> --verbose <bool>
        \\       oliver manifest --manifest <file> [--add <rel> | --verify]
        \\       oliver --version
        \\
        \\Reads a document from stdin and writes rendered HTML to stdout
        \\(XHTML with --to xhtml; HTML 4.01 Strict with --to html4-strict).
        \\serialize/scale write canonical
        \\Cooklang text (serialize --json dumps the typed Recipe model as
        \\JSON instead); menu writes the day/meal text dump. meta reads a
        \\document from stdin and writes the 7-field frontmatter JSON to
        \\stdout (--format json only). wrap reads --template, --meta-json,
        \\--body files and --assets-root prefix, resolves the 7-token
        \\template dialect ($title$/$description$/$author$/$date$/$palette$
        \\/$assets_root$/$body$, html-escaped meta + literal assets/body),
        \\and writes the result to stdout. plan walks --content-dir for
        \\*.md/*.textile/*.cook and writes the 13-col batch TSV to stdout.
        \\manifest --add dedups --manifest or --verify exits 0. --version prints
        \\the version and the embedded source commit (CI builds).
        \\scale --factor accepts the same scalable quantity forms as amounts
        \\(2, 1/2, 1.5, 1 1/2; quote values containing spaces).
        \\
        \\Stdin budget (render/serialize/scale/menu/meta):
        \\  --max-input-bytes <n>  (decimal bytes; default 67108864 = 64 MiB)
        \\  Exact-limit input passes; larger input fails with InputTooLarge.
        \\
        \\Markdown extensions (render --from markdown, all off by default):
        \\  --wikilinks  --callouts  --smartypants  --footnotes
        \\  --definition-lists  --heading-attributes  --strikethrough
        \\  --highlights  (Obsidian ==mark== highlights)
        \\  --math  (Obsidian $…$ and $$…$$ TeX math)
        \\  --comments  (Obsidian %%…%% comments)
        \\  --embeds  (Obsidian ![[x]] embeds)
        \\  --obsidian  (the Obsidian preset: wikilinks, embeds, callouts,
        \\               highlights, comments, math, strikethrough,
        \\               task lists, footnotes)
        \\  --heading-ids  (GFM-style auto ids on headings)
        \\  --task-lists  (GFM checkboxes on list items)
        \\Front matter (render with any frontend, off by default):
        \\  --frontmatter yaml|toml
        \\Raw HTML (render with any frontend):
        \\  --raw-html allowed|escaped|rejected  (default allowed)
        \\
    , .{});
}

// ---------------------------------------------------------------------------
// The `wrap` command dispatch: reads three files from disk, resolves the
// template dialect, and writes the result to stdout.
// ---------------------------------------------------------------------------

/// Reads a file into allocated memory. Returns the owned bytes; the caller
/// frees with the same allocator. The file is closed before return.
fn readFileAlloc(gpa: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    // Use a streaming reader to fill a growing buffer.
    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(gpa);
    var tmp: [8192]u8 = undefined;
    while (true) {
        const n = file.readStreaming(io, &.{&tmp}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) break;
        try buf.appendSlice(gpa, tmp[0..n]);
    }
    return try buf.toOwnedSlice(gpa);
}

/// Dispatches the `oliver wrap` command: reads --template, --meta-json,
/// --body files and --assets-root from disk, resolves the template dialect,
/// and writes the result to stdout. Returns the exit code (0 = success).
fn wrapDispatch(
    gpa: std.mem.Allocator,
    io: std.Io,
    cfg: RunConfig,
    output: Output,
) !u8 {
    const meta_json = readFileAlloc(gpa, io, cfg.wrap_meta_json.?) catch |err| {
        try output.print(.stderr, "oliver wrap: cannot read --meta-json {s}: {s}\n", .{ cfg.wrap_meta_json.?, @errorName(err) });
        return 1;
    };
    defer gpa.free(meta_json);
    const template = readFileAlloc(gpa, io, cfg.wrap_template.?) catch |err| {
        try output.print(.stderr, "oliver wrap: cannot read --template {s}: {s}\n", .{ cfg.wrap_template.?, @errorName(err) });
        return 1;
    };
    defer gpa.free(template);
    const body = readFileAlloc(gpa, io, cfg.wrap_body.?) catch |err| {
        try output.print(.stderr, "oliver wrap: cannot read --body {s}: {s}\n", .{ cfg.wrap_body.?, @errorName(err) });
        return 1;
    };
    defer gpa.free(body);

    wrap.wrap(gpa, meta_json, template, body, cfg.wrap_assets_root.?, output.stdout) catch |err| {
        if (err == error.WriteFailed) return error.StdoutWriteFailed;
        try output.print(.stderr, "oliver wrap: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

/// Dispatches `oliver plan`: walks --content-dir and writes the 13-col TSV
/// to stdout. On basename collision or a tab/newline-corrupting value
/// exits 1 with a message on stderr.
fn planDispatch(
    gpa: std.mem.Allocator,
    io: std.Io,
    cfg: RunConfig,
    output: Output,
) !u8 {
    plan.run(gpa, io, cfg.plan_content_dir.?, cfg.plan_output_dir.?, cfg.plan_template_dir.?, cfg.plan_meta_dir.?, cfg.plan_default_template.?, cfg.plan_oliver_bin.?, cfg.plan_root_dir.?, cfg.plan_dry_run.?, cfg.plan_verbose.?, output.stdout, output.stderr) catch |err| {
        if (err == error.WriteFailed) return error.StdoutWriteFailed;
        if (err == error.StderrWriteFailed) return err;
        if (err == error.Collision or err == error.UnsafeTsvField) return 1;
        try output.print(.stderr, "oliver plan: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

/// Dispatches `oliver manifest`: --add dedups or --verify no-ops.
fn manifestDispatch(
    gpa: std.mem.Allocator,
    io: std.Io,
    cfg: RunConfig,
    output: Output,
) !u8 {
    manifest.run(gpa, io, cfg.manifest_path.?, cfg.manifest_add, cfg.manifest_verify) catch |err| {
        try output.print(.stderr, "oliver manifest: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

/// `--version` is a requested outcome: print the package version and, for
/// CI builds that embedded one, the exact source commit, then exit 0.
/// Written to stdout (not stderr) so a consumer can parse it: an
/// installer asserts the reported commit equals its pin.
fn version(output: Output) Output.Error!void {
    if (build_options.commit.len == 0) {
        try output.print(.stdout, "oliver {s}\n", .{build_options.version});
    } else {
        try output.print(.stdout, "oliver {s} (commit {s})\n", .{ build_options.version, build_options.commit });
    }
}

// ---------------------------------------------------------------------------
// CLI output, dispatch, and argument parsing tests.
// ---------------------------------------------------------------------------

const testing = std.testing;

test "cli: stdin budget defaults to 64 MiB and accepts decimal overrides" {
    const cfg = try parseArgs(&.{ "render", "--from", "markdown" });
    try testing.expectEqual(@as(usize, 67108864), cfg.max_input_bytes);
    const custom = try parseArgs(&.{ "--max-input-bytes", "8192", "render", "--from", "textile" });
    try testing.expectEqual(@as(usize, 8192), custom.max_input_bytes);
    const zero = try parseArgs(&.{ "serialize", "--from", "cooklang", "--max-input-bytes", "0" });
    try testing.expectEqual(@as(usize, 0), zero.max_input_bytes);
    const menu_cfg = try parseArgs(&.{ "menu", "--from", "cooklang", "--max-input-bytes", "1" });
    try testing.expectEqual(@as(usize, 1), menu_cfg.max_input_bytes);
    const scale_cfg = try parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--max-input-bytes", "2" });
    try testing.expectEqual(@as(usize, 2), scale_cfg.max_input_bytes);
    const meta_cfg = try parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", "--max-input-bytes", "3" });
    try testing.expectEqual(@as(usize, 3), meta_cfg.max_input_bytes);
}

test "cli: stdin budget rejects missing, malformed, overflowing, and duplicated values" {
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--max-input-bytes" }));
    for ([_][]const u8{ "", "-1", "+1", "1_000", "1.5", "64MiB", "0x10", " 1", "18446744073709551616" }) |value| {
        try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--max-input-bytes", value }));
    }
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--max-input-bytes", "1", "--max-input-bytes", "2" }));
}

test "cli: stdin budget is rejected for filesystem-only commands" {
    try testing.expectError(error.Usage, parseArgs(&.{ "wrap", "--template", "t", "--meta-json", "m", "--assets-root", "a", "--body", "b", "--max-input-bytes", "1" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "plan", "--content-dir", "c", "--output-dir", "o", "--template-dir", "t", "--meta-dir", "m", "--default-template", "d", "--oliver-bin", "b", "--root-dir", "r", "--dry-run", "true", "--verbose", "false", "--max-input-bytes", "1" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "manifest", "--manifest", "m", "--verify", "--max-input-bytes", "1" }));
}

fn expectOutputFailure(args: []const []const u8, bytes: []const u8, stream: Output.Stream) !void {
    // An unbuffered failing writer fails during write. A buffered one accepts
    // the small output and fails only when the shared CLI path flushes it.
    for ([_]usize{ 0, 4096 }) |capacity| {
        var buffer: [4096]u8 = undefined;
        var failing: std.Io.Writer = .failing;
        failing.buffer = buffer[0..capacity];
        var healthy = std.Io.Writer.Allocating.init(testing.allocator);
        defer healthy.deinit();
        var input: std.Io.Reader = .fixed(bytes);
        const output: Output = switch (stream) {
            .stdout => .{ .stdout = &failing, .stderr = &healthy.writer },
            .stderr => .{ .stdout = &healthy.writer, .stderr = &failing },
        };
        try testing.expectEqual(@as(u8, 1), try runCli(testing.allocator, testing.io, args, &input, output));
        const diagnostic = try std.fmt.allocPrint(testing.allocator, "oliver: {s} {s} failed: WriteFailed\n", .{
            @tagName(stream), if (capacity == 0) "write" else "flush",
        });
        defer testing.allocator.free(diagnostic);
        try testing.expect(std.mem.endsWith(u8, healthy.written(), diagnostic));
    }
}

test "cli: every stdout command fails on write and flush errors" {
    const cases = [_]struct { args: []const []const u8, input: []const u8 }{
        .{ .args = &.{"--version"}, .input = "" },
        .{ .args = &.{ "meta", "--from", "markdown", "--format", "json" }, .input = "# Hello\n" },
        .{ .args = &.{ "meta", "--from", "textile", "--format", "json" }, .input = "h1. Hello\n" },
        .{ .args = &.{ "meta", "--from", "cooklang", "--format", "json" }, .input = "Add @salt.\n" },
        .{ .args = &.{ "render", "--from", "markdown" }, .input = "# Hello\n" },
        .{ .args = &.{ "render", "--from", "textile" }, .input = "h1. Hello\n" },
        .{ .args = &.{ "render", "--from", "cooklang" }, .input = "Add @salt.\n" },
        .{ .args = &.{ "serialize", "--from", "cooklang" }, .input = "Add @salt.\n" },
        .{ .args = &.{ "serialize", "--from", "cooklang", "--json" }, .input = "Add @salt.\n" },
        .{ .args = &.{ "scale", "--from", "cooklang", "--factor", "2" }, .input = "Add @salt{1%g}.\n" },
        .{ .args = &.{ "menu", "--from", "cooklang" }, .input = "= Monday\n@./recipe{2}\n" },
    };
    for (cases) |case| try expectOutputFailure(case.args, case.input, .stdout);
}

test "cli: diagnostics, help, usage, and error messages check stderr writes and flushes" {
    const cases = [_]struct { args: []const []const u8, input: []const u8 }{
        .{ .args = &.{"--help"}, .input = "" },
        .{ .args = &.{}, .input = "" },
        .{ .args = &.{ "render", "--from", "markdown", "--diagnostics", "json" }, .input = "# Hello\n" },
        .{ .args = &.{ "render", "--from", "textile", "--diagnostics", "json" }, .input = "h1. Hello\n" },
        .{ .args = &.{ "render", "--from", "cooklang", "--diagnostics", "json" }, .input = "Add @salt.\n" },
        .{ .args = &.{ "render", "--from", "markdown", "--to", "xhtml" }, .input = "<b>raw</b>\n" },
        .{ .args = &.{ "render", "--from", "markdown", "--max-input-bytes", "4" }, .input = "# Hello\n" },
    };
    for (cases) |case| try expectOutputFailure(case.args, case.input, .stderr);
}

test "cli: wrap and plan check stdout writes and flushes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "meta.json", .data = "{}" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.html", .data = "<main>$body$</main>" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "body.md", .data = "Hello\n" });
    const base = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(base);
    const meta_path = try std.fs.path.join(testing.allocator, &.{ base, "meta.json" });
    defer testing.allocator.free(meta_path);
    const template_path = try std.fs.path.join(testing.allocator, &.{ base, "main.html" });
    defer testing.allocator.free(template_path);
    const body_path = try std.fs.path.join(testing.allocator, &.{ base, "body.md" });
    defer testing.allocator.free(body_path);
    try expectOutputFailure(&.{
        "wrap",          "--template", template_path, "--meta-json", meta_path,
        "--assets-root", "assets/",    "--body",      body_path,
    }, "", .stdout);
    try expectOutputFailure(&.{
        "plan",       "--content-dir", base,                 "--output-dir", "output",       "--template-dir", base,
        "--meta-dir", base,            "--default-template", template_path,  "--oliver-bin", "oliver",         "--root-dir",
        base,         "--dry-run",     "false",              "--verbose",    "false",
    }, "", .stdout);
    const missing = try std.fs.path.join(testing.allocator, &.{ base, "missing" });
    defer testing.allocator.free(missing);
    try expectOutputFailure(&.{
        "plan",       "--content-dir", missing,              "--output-dir", "output",       "--template-dir", base,
        "--meta-dir", base,            "--default-template", template_path,  "--oliver-bin", "oliver",         "--root-dir",
        base,         "--dry-run",     "false",              "--verbose",    "false",
    }, "", .stderr);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "body.textile", .data = "Hello\n" });
    try expectOutputFailure(&.{
        "plan",       "--content-dir", base,                 "--output-dir", "output",       "--template-dir", base,
        "--meta-dir", base,            "--default-template", template_path,  "--oliver-bin", "oliver",         "--root-dir",
        base,         "--dry-run",     "false",              "--verbose",    "false",
    }, "", .stderr);
}

test "cli: failure to write the error diagnostic still exits nonzero" {
    for ([_]usize{ 0, 4096 }) |capacity| {
        var out_buf: [4096]u8 = undefined;
        var err_buf: [4096]u8 = undefined;
        var stdout: std.Io.Writer = .failing;
        stdout.buffer = out_buf[0..capacity];
        var stderr: std.Io.Writer = .failing;
        stderr.buffer = err_buf[0..capacity];
        var input: std.Io.Reader = .fixed("# Hello\n");
        try testing.expectEqual(@as(u8, 1), try runCli(testing.allocator, testing.io, &.{
            "render", "--from", "markdown", "--diagnostics", "json",
        }, &input, .{ .stdout = &stdout, .stderr = &stderr }));
    }
}

test "cli: successful output preserves stdout and diagnostics bytes" {
    var stdout = std.Io.Writer.Allocating.init(testing.allocator);
    defer stdout.deinit();
    var stderr = std.Io.Writer.Allocating.init(testing.allocator);
    defer stderr.deinit();
    var input: std.Io.Reader = .fixed("# Hello\n");
    try testing.expectEqual(@as(u8, 0), try runCli(testing.allocator, testing.io, &.{
        "render", "--from", "markdown", "--diagnostics", "json",
    }, &input, .{ .stdout = &stdout.writer, .stderr = &stderr.writer }));
    try testing.expectEqualStrings("<h1>Hello</h1>\n", stdout.written());
    try testing.expectEqualStrings("[]", stderr.written());
}

test "cli: default profile is html and --to xhtml selects the xhtml profile" {
    const cfg = try parseArgs(&.{ "render", "--from", "markdown" });
    try testing.expectEqual(oliver.OutputProfile.html, cfg.profile);
    try testing.expectEqual(oliver.Dialect.markdown, cfg.dialect.?);

    const xhtml_cfg = try parseArgs(&.{ "render", "--from", "textile", "--to", "xhtml" });
    try testing.expectEqual(oliver.OutputProfile.xhtml, xhtml_cfg.profile);

    const explicit_html = try parseArgs(&.{ "render", "--from", "markdown", "--to", "html" });
    try testing.expectEqual(oliver.OutputProfile.html, explicit_html.profile);
}

test "cli: --to xhtml reaches the cooklang render path" {
    const cfg = try parseArgs(&.{ "render", "--from", "cooklang", "--to", "xhtml" });
    try testing.expect(cfg.cooklang);
    try testing.expectEqual(oliver.OutputProfile.xhtml, cfg.profile);
    try testing.expectEqual(Command.render, cfg.command);
}
test "cli: html4-strict selects both frontends and fails closed" {
    const md = try parseArgs(&.{ "render", "--from", "markdown", "--to", "html4-strict" });
    try testing.expectEqual(oliver.OutputProfile.html4_strict, md.profile);
    const ck = try parseArgs(&.{ "render", "--from", "cooklang", "--to", "html4-strict" });
    try testing.expectEqual(oliver.OutputProfile.html4_strict, ck.profile);
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--to", "html4-strict" }));
    try testing.expectError(error.RawHtmlNotHtml4Strict, renderWith(testing.allocator, md, "<b>raw</b>\n"));
    try testing.expectError(error.OrderedListStartNotHtml4Strict, renderWith(testing.allocator, md, "3. item\n"));
    const escaped = try parseArgs(&.{ "render", "--from", "textile", "--to", "html4-strict", "--raw-html", "escaped" });
    const output = try renderWith(testing.allocator, escaped, "pre. <b>text</b>\n");
    defer testing.allocator.free(output);
    try testing.expect(std.mem.indexOf(u8, output, "&lt;b&gt;text&lt;/b&gt;") != null);
}

test "cli: missing, duplicated, or conflicting subcommands are rejected" {
    // Regression (issue #57): a bare `--from cooklang` used to be
    // accepted and silently dispatch to render; now the subcommand is
    // required and may appear exactly once.
    try testing.expectError(error.Usage, parseArgs(&.{ "--from", "cooklang" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "render" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "serialize" }));
    try testing.expectError(error.Usage, parseArgs(&.{}));
}

test "cli: flags are scoped to the command that owns them" {
    // `--factor`/`--servings` belong to `scale` only.
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "cooklang", "--factor", "2" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--factor", "2" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--servings", "4" }));
}

test "cli: --from must name a supported dialect and appear at most once" {
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "asciidoc" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--from", "cooklang" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "cooklang", "--from", "markdown" }));
}

test "cli: --help and -h are requested outcomes, not errors" {
    try testing.expectError(error.Help, parseArgs(&.{"--help"}));
    try testing.expectError(error.Help, parseArgs(&.{ "render", "--from", "markdown", "-h" }));
}

test "cli: --version is a requested outcome, not an error" {
    try testing.expectError(error.Version, parseArgs(&.{"--version"}));
    try testing.expectError(error.Version, parseArgs(&.{ "render", "--from", "markdown", "--version" }));
}

test "cli: invalid --to values and missing values fail clearly" {
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--to", "xml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--to" }));
}

test "cli: --to appears at most once" {
    // A second `--to` would contradict the first (the --from rule):
    // every order and every repetition is a usage error, never
    // last-one-wins (issue #166).
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--to", "html", "--to", "xhtml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--to", "xhtml", "--to", "html" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--to", "html", "--to", "html" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--to", "xhtml", "--to", "html4-strict" }));
}

test "cli: wrap/plan/manifest flags are scoped to their own commands" {
    // The filesystem commands own closed flag sets; a wrap/plan/manifest
    // flag on any other command is a usage error, never silently ignored
    // (issue #156).
    for ([_][]const u8{ "--template", "--meta-json", "--assets-root", "--body" }) |flag| {
        try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", flag, "v" }));
    }
    for ([_][]const u8{ "--content-dir", "--output-dir", "--template-dir", "--meta-dir", "--default-template", "--oliver-bin", "--root-dir" }) |flag| {
        try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", flag, "v" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", flag, "v" }));
    }
    for ([_][]const u8{ "--dry-run", "--verbose" }) |flag| {
        try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", flag, "true" }));
        try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", flag, "true" }));
    }
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--manifest", "m", "--add", "x" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--verify" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--add", "x" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--servings", "2", "--manifest", "m", "--verify" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--add", "x" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "cooklang", "--format", "json", "--manifest", "m" }));

    // The scoping is symmetric inside the filesystem commands too.
    try testing.expectError(error.Usage, parseArgs(&.{
        "plan",               "--content-dir", "c",            "--output-dir", "o",          "--template-dir", "t",         "--meta-dir", "m",
        "--default-template", "d",             "--oliver-bin", "b",            "--root-dir", "r",              "--dry-run", "true",       "--verbose",
        "false",              "--body",        "b",
    }));
    try testing.expectError(error.Usage, parseArgs(&.{ "manifest", "--manifest", "m", "--verify", "--content-dir", "c" }));
    try testing.expectError(error.Usage, parseArgs(&.{
        "wrap", "--template", "t", "--meta-json", "m", "--assets-root", "a", "--body", "b", "--add", "x",
    }));
}

test "cli: --to is rejected on the non-HTML cooklang commands" {
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--to", "xhtml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--to", "html" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--to", "xhtml" }));
}

test "cli: cooklang-only commands and scale modes keep their rules" {
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "markdown" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--servings", "4" }));
    const ok = try parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "3/2" });
    try testing.expectEqual(@as(u32, 3), ok.factor_num.?);
    try testing.expectEqual(@as(u32, 2), ok.factor_den.?);
}

test "cli: zero scale factors are rejected, not passed to the library" {
    // Regression (issue #55): a zero numerator used to reach
    // `scaleRecipe` and panic with a division by zero. Reject it at the
    // argument layer, symmetric with `--servings 0` and a zero `den`.
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "0" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "0/2" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2/0" }));
}

test "cli: --factor parses the full scalable grammar through parseFactor" {
    // The library's parseFactor owns the grammar, so the CLI accepts the
    // same scalable forms as amounts (issue #85) and rejects the same
    // non-canonical shapes, including leading zeros.
    const decimal = try parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "1.5" });
    try testing.expectEqual(@as(u32, 3), decimal.factor_num.?);
    try testing.expectEqual(@as(u32, 2), decimal.factor_den.?);
    const mixed = try parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "1 1/2" });
    try testing.expectEqual(@as(u32, 3), mixed.factor_num.?);
    try testing.expectEqual(@as(u32, 2), mixed.factor_den.?);
    const spaced = try parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "1 / 2" });
    try testing.expectEqual(@as(u32, 1), spaced.factor_num.?);
    try testing.expectEqual(@as(u32, 2), spaced.factor_den.?);

    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "01/2" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "1/2/3" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "some" }));
    // Above the u32 cap that matches ScaleBy.factor (issue #86).
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "4294967296" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "1/4294967296" }));

    // Duplicate value flags contradict each other (the --from rule).
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--factor", "3" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--servings", "2", "--servings", "4" }));
}

test "cli: --factor grammar reaches the scale path end to end" {
    const allocator = std.testing.allocator;
    const decimal = try parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "1.5" });
    const out = try scaleWith(allocator, "Add @x{2}.\n", decimal);
    defer allocator.free(out);
    try testing.expectEqualStrings("Add @x{3}.\n", out);

    const mixed = try parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "1 1/2" });
    const out2 = try scaleWith(allocator, "Add @flour{2%cup}.\n", mixed);
    defer allocator.free(out2);
    try testing.expectEqualStrings("Add @flour{3%cup}.\n", out2);
}

test "cli: markdown extension flags are scoped to render --from markdown" {
    const wl = try parseArgs(&.{ "render", "--from", "markdown", "--wikilinks" });
    try testing.expect(wl.wikilinks);
    const co = try parseArgs(&.{ "render", "--from", "markdown", "--callouts" });
    try testing.expect(co.callouts);
    const sp = try parseArgs(&.{ "render", "--from", "markdown", "--smartypants" });
    try testing.expect(sp.smartypants);
    const hi = try parseArgs(&.{ "render", "--from", "markdown", "--heading-ids" });
    try testing.expect(hi.heading_ids);
    const tl = try parseArgs(&.{ "render", "--from", "markdown", "--task-lists" });
    try testing.expect(tl.task_lists);
    const all = try parseArgs(&.{ "render", "--from", "markdown", "--footnotes", "--definition-lists", "--heading-attributes", "--strikethrough" });
    try testing.expect(all.footnotes and all.definition_lists and all.heading_attributes and all.strikethrough);

    // A flag that cannot apply is an error (the --to-on-serialize rule).
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "textile", "--wikilinks" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "cooklang", "--smartypants" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "textile", "--heading-ids" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "textile", "--task-lists" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--callouts" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--footnotes" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--wikilinks" }));
}

test "cli: --frontmatter is a render option shared by every frontend" {
    const md = try parseArgs(&.{ "render", "--from", "markdown", "--frontmatter", "yaml" });
    try testing.expectEqual(oliver.frontmatter.Option.yaml, md.frontmatter.?);
    const tx = try parseArgs(&.{ "render", "--from", "textile", "--frontmatter", "toml" });
    try testing.expectEqual(oliver.frontmatter.Option.toml, tx.frontmatter.?);
    const ck = try parseArgs(&.{ "render", "--from", "cooklang", "--frontmatter", "yaml" });
    try testing.expectEqual(oliver.frontmatter.Option.yaml, ck.frontmatter.?);

    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--frontmatter", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--frontmatter" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--frontmatter", "yaml", "--frontmatter", "toml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--frontmatter", "yaml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--frontmatter", "yaml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--frontmatter", "yaml" }));
}

test "cli: the four new markdown extensions render end to end" {
    const allocator = std.testing.allocator;

    // Wikilinks resolve under the default policy (target percent-encoded
    // href, label orelse target as text).
    const wl = try parseArgs(&.{ "render", "--from", "markdown", "--wikilinks" });
    const wl_out = try renderWith(allocator, wl, "See [[Page Name]] now.\n");
    defer allocator.free(wl_out);
    try testing.expect(std.mem.indexOf(u8, wl_out, "<a href=\"Page%20Name\">Page Name</a>") != null);

    // Callouts become the semantic box with the inline-parsed title.
    const co = try parseArgs(&.{ "render", "--from", "markdown", "--callouts" });
    const co_out = try renderWith(allocator, co, "> [!note] Title\n> body\n");
    defer allocator.free(co_out);
    try testing.expect(std.mem.indexOf(u8, co_out, "<div class=\"callout callout-note\">") != null);
    try testing.expect(std.mem.indexOf(u8, co_out, "<div class=\"callout-title\">Title</div>") != null);

    // Smart typography applies the curly quotes and the em dash.
    const sp = try parseArgs(&.{ "render", "--from", "markdown", "--smartypants" });
    const sp_out = try renderWith(allocator, sp, "\"Hello\" -- world\n");
    defer allocator.free(sp_out);
    try testing.expect(std.mem.indexOf(u8, sp_out, "“Hello” — world") != null);

    // Front matter: the fence is consumed and the body renders; the same
    // input without the flag keeps `---` a thematic break (control).
    const fm = try parseArgs(&.{ "render", "--from", "markdown", "--frontmatter", "yaml" });
    const fm_out = try renderWith(allocator, fm, "---\ntitle: Hello\n---\n\n# Doc\n");
    defer allocator.free(fm_out);
    try testing.expect(std.mem.indexOf(u8, fm_out, "<h1>Doc</h1>") != null);
    try testing.expect(std.mem.indexOf(u8, fm_out, "<hr") == null);
    const plain = try parseArgs(&.{ "render", "--from", "markdown" });
    const plain_out = try renderWith(allocator, plain, "---\ntitle: Hello\n---\n\n# Doc\n");
    defer allocator.free(plain_out);
    try testing.expect(std.mem.indexOf(u8, plain_out, "<hr") != null);
}

test "cli: the legacy markdown extensions render end to end" {
    const allocator = std.testing.allocator;

    const dl = try parseArgs(&.{ "render", "--from", "markdown", "--definition-lists" });
    const dl_out = try renderWith(allocator, dl, "Term\n: definition\n");
    defer allocator.free(dl_out);
    try testing.expect(std.mem.indexOf(u8, dl_out, "<dl>") != null);
    try testing.expect(std.mem.indexOf(u8, dl_out, "<dt>Term</dt>") != null);

    const ha = try parseArgs(&.{ "render", "--from", "markdown", "--heading-attributes" });
    const ha_out = try renderWith(allocator, ha, "# Head {#id .cls}\n");
    defer allocator.free(ha_out);
    try testing.expect(std.mem.indexOf(u8, ha_out, "<h1 id=\"id\" class=\"cls\">Head</h1>") != null);

    const st = try parseArgs(&.{ "render", "--from", "markdown", "--strikethrough" });
    const st_out = try renderWith(allocator, st, "~~gone~~\n");
    defer allocator.free(st_out);
    try testing.expect(std.mem.indexOf(u8, st_out, "<p><del>gone</del></p>") != null);

    // Footnotes have a render side too: the references and the section
    // emit only when the render option is on (renderWith threads it).
    const fn_ = try parseArgs(&.{ "render", "--from", "markdown", "--footnotes" });
    const fn_out = try renderWith(allocator, fn_, "Ref[^1].\n\n[^1]: note\n");
    defer allocator.free(fn_out);
    try testing.expect(std.mem.indexOf(u8, fn_out, "class=\"footnote-ref\"") != null);
    try testing.expect(std.mem.indexOf(u8, fn_out, "<section class=\"footnotes\"") != null);
}

test "cli: --task-lists renders GFM checkboxes end to end" {
    const allocator = std.testing.allocator;

    // Checked and unchecked items get the disabled input; the checkbox is
    // the item's first content, the rest is the label.
    const tl = try parseArgs(&.{ "render", "--from", "markdown", "--task-lists" });
    const tl_out = try renderWith(allocator, tl, "- [ ] foo\n- [x] bar\n");
    defer allocator.free(tl_out);
    try testing.expect(std.mem.indexOf(u8, tl_out, "<input type=\"checkbox\" disabled=\"\" />foo") != null);
    try testing.expect(std.mem.indexOf(u8, tl_out, "<input type=\"checkbox\" disabled=\"\" checked=\"\" />bar") != null);

    // Off by default: the same input keeps the checkbox literal (control).
    const plain = try parseArgs(&.{ "render", "--from", "markdown" });
    const plain_out = try renderWith(allocator, plain, "- [ ] foo\n");
    defer allocator.free(plain_out);
    try testing.expect(std.mem.indexOf(u8, plain_out, "<input type=\"checkbox\"") == null);
    try testing.expect(std.mem.indexOf(u8, plain_out, "<li>[ ] foo</li>") != null);

    // Mid-content and plain-paragraph checkboxes stay literal even on.
    const mid_out = try renderWith(allocator, tl, "- foo [ ] bar\n\n[ ] paragraph\n");
    defer allocator.free(mid_out);
    try testing.expect(std.mem.indexOf(u8, mid_out, "<input type=\"checkbox\"") == null);
    try testing.expect(std.mem.indexOf(u8, mid_out, "<li>foo [ ] bar</li>") != null);
}

test "cli: --raw-html is a render-only value flag with three policies" {
    const al = try parseArgs(&.{ "render", "--from", "markdown", "--raw-html", "allowed" });
    try testing.expectEqual(oliver.html.RawHtmlPolicy.allowed, al.raw_html);
    const es = try parseArgs(&.{ "render", "--from", "textile", "--raw-html", "escaped" });
    try testing.expectEqual(oliver.html.RawHtmlPolicy.escaped, es.raw_html);
    const rej = try parseArgs(&.{ "render", "--from", "cooklang", "--raw-html", "rejected" });
    try testing.expectEqual(oliver.html.RawHtmlPolicy.rejected, rej.raw_html);

    // The default is `allowed` (verbatim, corpus unchanged).
    const plain = try parseArgs(&.{ "render", "--from", "markdown" });
    try testing.expectEqual(oliver.html.RawHtmlPolicy.allowed, plain.raw_html);

    // Invalid values, missing values, and duplicates are usage errors.
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--raw-html", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--raw-html" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--raw-html", "escaped", "--raw-html", "rejected" }));

    // Render-only, like --to: rejected on the other commands.
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--raw-html", "escaped" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--raw-html", "escaped" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--raw-html", "escaped" }));
}

test "cli: footnotes rewrite local destinations but leave code, text and external URLs alone" {
    const input =
        \\Read[^a] and [^b].
        \\
        \\[^a]: [a](p.md?q=1#part) ![b](p.cook) [remote](https://example.org/p.md)
        \\[^b]: ![c](p.textile#part) [d](p.cook) `[e](p.md)` p.md
    ;
    const cfg = try parseArgs(&.{ "render", "--from", "markdown", "--footnotes" });
    const out = try renderWith(testing.allocator, cfg, input);
    defer testing.allocator.free(out);
    for ([_][]const u8{
        "href=\"p.html?q=1#part\"",
        "src=\"p.html\" alt=\"b\"",
        "href=\"https://example.org/p.md\"",
        "src=\"p.html#part\" alt=\"c\"",
        "href=\"p.html\">d</a> <code>[e](p.md)</code> p.md",
    }) |fragment| try testing.expect(std.mem.indexOf(u8, out, fragment) != null);

    var result = try oliver.parse(testing.allocator, input, .markdown, .{ .markdown = .{ .footnotes = true } });
    defer result.deinit();
    var aw = std.Io.Writer.Allocating.init(testing.allocator);
    defer aw.deinit();
    try oliver.html.render(testing.allocator, &aw.writer, &result.document, .{ .footnotes = true });
    try testing.expect(std.mem.indexOf(u8, aw.written(), "href=\"p.md?q=1#part\"") != null);
    try testing.expect(std.mem.indexOf(u8, aw.written(), "src=\"p.cook\"") != null);
}

test "cli: --raw-html escapes and rejects raw content end to end" {
    const allocator = std.testing.allocator;

    // Escaped: raw inline and block HTML become escaped text.
    const es = try parseArgs(&.{ "render", "--from", "markdown", "--raw-html", "escaped" });
    const es_out = try renderWith(allocator, es, "A <b>bold</b> tag.\n\n<div>\nblock\n</div>\n");
    defer allocator.free(es_out);
    try testing.expect(std.mem.indexOf(u8, es_out, "<p>A &lt;b&gt;bold&lt;/b&gt; tag.</p>") != null);
    try testing.expect(std.mem.indexOf(u8, es_out, "&lt;div&gt;") != null);
    try testing.expect(std.mem.indexOf(u8, es_out, "<b>") == null);

    // Rejected: the render fails with the policy error (main prints the
    // actionable hint; the shared renderWith surfaces the error).
    const rej = try parseArgs(&.{ "render", "--from", "markdown", "--raw-html", "rejected" });
    try testing.expectError(error.RawHtmlRejected, renderWith(allocator, rej, "A <b>bold</b> tag.\n"));

    // The default passes the bytes through verbatim (control).
    const plain = try parseArgs(&.{ "render", "--from", "markdown" });
    const plain_out = try renderWith(allocator, plain, "A <b>bold</b> tag.\n");
    defer allocator.free(plain_out);
    try testing.expect(std.mem.indexOf(u8, plain_out, "<p>A <b>bold</b> tag.</p>") != null);
}

test "cli: --heading-ids renders GFM-style heading ids end to end" {
    const allocator = std.testing.allocator;
    const hi = try parseArgs(&.{ "render", "--from", "markdown", "--heading-ids" });
    const hi_out = try renderWith(allocator, hi, "# Head\n\n## A \"quoted\" -- heading!\n");
    defer allocator.free(hi_out);
    try testing.expect(std.mem.indexOf(u8, hi_out, "<h1 id=\"head\">Head</h1>") != null);
    try testing.expect(std.mem.indexOf(u8, hi_out, "<h2 id=\"a-quoted----heading\">") != null);

    const edges = try renderWith(allocator, hi, "# -A-\n\n# 漢字\n");
    defer allocator.free(edges);
    try testing.expectEqualStrings("<h1 id=\"-a\">-A-</h1>\n<h1>漢字</h1>\n", edges);
}

test "cli: --frontmatter reaches the cooklang render path" {
    const allocator = std.testing.allocator;
    const input = "+++\ntitle = \"x\"\n+++\nAdd @salt.\n";

    // With --frontmatter toml the +++ fence is consumed; the default
    // (yaml sniffing) leaves it as body text.
    const toml = try parseArgs(&.{ "render", "--from", "cooklang", "--frontmatter", "toml" });
    var result = try oliver.cooklang.parse(allocator, input, cooklangParseOptions(toml));
    defer result.deinit();
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    try oliver.cooklang_html.render(allocator, &aw.writer, &result.recipe, .{ .profile = toml.profile });
    var out = aw.toArrayList();
    defer out.deinit(allocator);
    try testing.expect(std.mem.indexOf(u8, out.items, "+++") == null);

    const plain = try parseArgs(&.{ "render", "--from", "cooklang" });
    var result2 = try oliver.cooklang.parse(allocator, input, cooklangParseOptions(plain));
    defer result2.deinit();
    var aw2 = std.Io.Writer.Allocating.init(allocator);
    defer aw2.deinit();
    try oliver.cooklang_html.render(allocator, &aw2.writer, &result2.recipe, .{ .profile = plain.profile });
    var out2 = aw2.toArrayList();
    defer out2.deinit(allocator);
    try testing.expect(std.mem.indexOf(u8, out2.items, "+++") != null);
}

test "cli: --diagnostics is a render-only value flag accepting json" {
    const ok = try parseArgs(&.{ "render", "--from", "markdown", "--diagnostics", "json" });
    try testing.expect(ok.diagnostics);
    const ck = try parseArgs(&.{ "render", "--from", "cooklang", "--diagnostics", "json" });
    try testing.expect(ck.diagnostics);

    // Only `json` is a valid value; missing and duplicate values are usage
    // errors, and the flag belongs to render only (the --to rule).
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--diagnostics", "text" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--diagnostics" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--diagnostics", "json", "--diagnostics", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--diagnostics", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--diagnostics", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--diagnostics", "json" }));
}

test "cli: --diagnostics json serializes parse diagnostics to JSON" {
    const allocator = std.testing.allocator;

    // Unclosed `---` with --frontmatter yaml: the opener is not front
    // matter (docs/FRONTMATTER.md), the bytes reach markdown unchanged
    // (thematic break), and the unclosed-frontmatter warning fires.
    const cfg = try parseArgs(&.{ "render", "--from", "markdown", "--frontmatter", "yaml", "--diagnostics", "json" });
    const outcome = try renderWithDiag(allocator, cfg, "---\ntitle: x\n");
    defer allocator.free(outcome.html);
    const json = outcome.diagnostics_json orelse return error.TestUnexpectedResult;
    defer allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "unclosed-frontmatter") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"severity\":\"warning\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"line\":1") != null);
    // The side channel never disturbs the HTML stream.
    try testing.expect(std.mem.indexOf(u8, outcome.html, "<hr") != null);

    // Clean input serializes an empty array, still valid JSON.
    const clean = try parseArgs(&.{ "render", "--from", "markdown", "--diagnostics", "json" });
    const clean_out = try renderWithDiag(allocator, clean, "# Hi\n");
    defer allocator.free(clean_out.html);
    const clean_json = clean_out.diagnostics_json orelse return error.TestUnexpectedResult;
    defer allocator.free(clean_json);
    try testing.expectEqualStrings("[]", clean_json);
}

test "cli: --diagnostics json reaches the cooklang render path" {
    const allocator = std.testing.allocator;
    const cfg = try parseArgs(&.{ "render", "--from", "cooklang", "--frontmatter", "yaml", "--diagnostics", "json" });
    var result = try oliver.cooklang.parse(allocator, "---\n+++\nAdd @salt.\n", cooklangParseOptions(cfg));
    defer result.deinit();
    const json = try diagnosticsJson(allocator, result.diagnostics);
    defer allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "unclosed-frontmatter") != null);
}

// ---------------------------------------------------------------------------
// `serialize --json` tests (issue #101).
// ---------------------------------------------------------------------------

/// Parses `input` and returns the owned JSON dump of the typed model.
fn serializeJsonT(allocator: std.mem.Allocator, input: []const u8, options: oliver.cooklang.ParseOptions) ![]u8 {
    var result = try oliver.cooklang.parse(allocator, input, options);
    defer result.deinit();
    return recipeJson(allocator, &result.recipe);
}

test "cli: --json is a serialize-only value-less flag" {
    const ok = try parseArgs(&.{ "serialize", "--from", "cooklang", "--json" });
    try testing.expect(ok.json);
    try testing.expectEqual(Command.serialize, ok.command);

    // A second `--json` would contradict the first (the --from rule).
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--json", "--json" }));

    // Serialize-only: rejected on render, scale, and menu (the --to rule).
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "cooklang", "--json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "scale", "--from", "cooklang", "--factor", "2", "--json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "menu", "--from", "cooklang", "--json" }));
}

test "cli: serialize --json dumps an empty recipe" {
    const allocator = std.testing.allocator;
    const json = try serializeJsonT(allocator, "", .{});
    defer allocator.free(json);
    try testing.expectEqualStrings("{\"frontmatter\":null,\"metadata\":null,\"blocks\":[]}", json);
}

test "cli: serialize --json dumps the typed model for a representative recipe" {
    const allocator = std.testing.allocator;
    // A step with an ingredient (quantity+units), cookware, and a timer;
    // a section whose blocks follow it; a note — the contract's block
    // kinds, with the section flattened to a header.
    const input = "Add @ground black pepper{2%g} and #pan{2}, then ~{25%minutes}.\n" ++
        "= Sauce\n" ++
        "Mix @cheese{100%g}(grated).\n" ++
        "\n" ++
        "> keep it moving\n";
    const json = try serializeJsonT(allocator, input, .{});
    defer allocator.free(json);

    // Step parts carry their kind, values, and exact spans.
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"step\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"ingredient\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"name\":\"ground black pepper\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"name_span\":{\"start\":5,\"end\":24}") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"quantity\":\"2\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"quantity_span\":{\"start\":25,\"end\":26}") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"units\":\"g\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"units_span\":{\"start\":27,\"end\":28}") != null);
    // Nulls are emitted as null, per the contract.
    try testing.expect(std.mem.indexOf(u8, json, "\"preparation\":null") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"span\":{\"start\":4,\"end\":29}") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"cookware\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"name\":\"pan\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"timer\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"units\":\"minutes\"") != null);

    // Sections are headers; the note carries its text.
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"section\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"name\":\"Sauce\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"name_span\":{\"start\":65,\"end\":70}") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"note\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"text\":\"keep it moving\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"preparation\":\"grated\"") != null);
    // The section's content follows the header at the top level (source
    // order): the note appears after the section object.
    const sec = std.mem.indexOf(u8, json, "\"kind\":\"section\"").?;
    const note = std.mem.indexOf(u8, json, "\"kind\":\"note\"").?;
    try testing.expect(sec < note);
}

test "cli: serialize --json rebases spans into the original source" {
    const allocator = std.testing.allocator;
    // Front matter is stripped before parsing, so block/part spans are
    // body-relative; the dump must rebase them so every span is a half-
    // open byte range into the original input (frontmatter ends at 17,
    // the step starts at 17).
    const input = "---\ntitle: x\n---\nAdd @salt.\n";
    const json = try serializeJsonT(allocator, input, .{});
    defer allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "\"raw\":\"title: x\\n\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"span\":{\"start\":0,\"end\":17}") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"span\":{\"start\":17,\"end\":27}") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"name_span\":{\"start\":22,\"end\":26}") != null);
    // Braces-less tokens keep null quantity/units with their (empty) spans.
    try testing.expect(std.mem.indexOf(u8, json, "\"quantity\":null") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"quantity_span\":{\"start\":26,\"end\":26}") != null);
}

test "cli: serialize --json dumps parsed front matter metadata" {
    const allocator = std.testing.allocator;
    const input = "---\ntitle: x\nservings: 2\n---\nAdd @salt.\n";
    const json = try serializeJsonT(allocator, input, .{ .frontmatter = .yaml });
    defer allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "\"metadata\":{\"entries\":[" ++
        "{\"key\":\"title\",\"value\":{\"scalar\":\"x\"}}," ++
        "{\"key\":\"servings\",\"value\":{\"scalar\":\"2\"}}]}") != null);

    // Without --frontmatter yaml, the payload stays raw and metadata is
    // null (the same input, default options).
    const raw = try serializeJsonT(allocator, input, .{});
    defer allocator.free(raw);
    try testing.expect(std.mem.indexOf(u8, raw, "\"metadata\":null") != null);
}

test "cli: serialize --json keeps recipe references as literal text" {
    const allocator = std.testing.allocator;
    const input = "Pour over with @./sauces/Hollandaise{150%g}.\n";
    const json = try serializeJsonT(allocator, input, .{});
    defer allocator.free(json);
    // The contract has no recipe-reference part kind: the token is text
    // with its exact span, and no ingredient is emitted for it.
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"text\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"text\":\"@./sauces/Hollandaise{150%g}\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"span\":{\"start\":15,\"end\":43}") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"ingredient\"") == null);
}

test "cli: serialize --json leaves canonical .cook output untouched" {
    const allocator = std.testing.allocator;
    const input = "Mix @flour{200%g} and @water{100%ml}.\n";
    var result = try oliver.cooklang.parse(allocator, input, .{});
    defer result.deinit();
    // Dumping the JSON first is read-only: the canonical text must match
    // the plain serialize output byte for byte.
    const json = try recipeJson(allocator, &result.recipe);
    defer allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "\"quantity\":\"200\"") != null);

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    try oliver.cooklang_serialize.serialize(allocator, &aw.writer, &result.recipe, .{});
    var out = aw.toArrayList();
    defer out.deinit(allocator);
    try testing.expectEqualStrings("Mix @flour{200%g} and @water{100%ml}.\n", out.items);
}

test "cli: meta --from and --format json are required and scoped" {
    const ok = try parseArgs(&.{ "meta", "--from", "markdown", "--format", "json" });
    try testing.expectEqual(Command.meta, ok.command);
    try testing.expect(ok.meta_format);
    try testing.expectEqual(oliver.Dialect.markdown, ok.dialect.?);
    const ok2 = try parseArgs(&.{ "meta", "--from", "textile", "--format", "json" });
    try testing.expectEqual(oliver.Dialect.textile, ok2.dialect.?);
    const ok3 = try parseArgs(&.{ "meta", "--from", "cooklang", "--format", "json" });
    try testing.expect(ok3.cooklang);

    // Missing or invalid flags are usage errors.
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--format", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "xml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "asciidoc", "--format", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--from", "textile", "--format", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", "--format", "json" }));

    // Flags must belong to meta: --to, --frontmatter, --diagnostics, --json, markdown extensions rejected.
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", "--to", "html" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", "--frontmatter", "yaml" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", "--diagnostics", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", "--json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "markdown", "--format", "json", "--wikilinks" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "meta", "--from", "textile", "--format", "json", "--callouts" }));

    // And meta flags are rejected on other commands.
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--format", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "serialize", "--from", "cooklang", "--format", "json" }));
    try testing.expectError(error.Usage, parseArgs(&.{ "render", "--from", "markdown", "--frontmatter", "yaml", "--format", "json" }));
}

test "cli: meta --help is a requested outcome" {
    try testing.expectError(error.Help, parseArgs(&.{ "meta", "--from", "markdown", "--help" }));
    try testing.expectError(error.Help, parseArgs(&.{ "meta", "--help" }));
    try testing.expectError(error.Help, parseArgs(&.{"--help"}));
}

test "cli: meta extracts 7-string JSON end to end" {
    const allocator = std.testing.allocator;
    const input = "---\ntitle: Probe\ndescription: hi\nauthor: Ada\n---\nbody\n";
    const json = try meta.extractJson(allocator, input);
    defer allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "\"title\":\"Probe\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"description\":\"hi\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"author\":\"Ada\"") != null);
    // Exactly 7 keys, always strings, missing → "".
    try testing.expect(std.mem.indexOf(u8, json, "\"date\":\"\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"template\":\"\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"palette\":\"\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"render_profile\":\"\"") != null);
}

test "cli: meta render path is unaffected — flag-gated frontmatter still required" {
    const allocator = std.testing.allocator;
    // Default render keeps --- as thematic break (no auto-strip in S1).
    const plain = try parseArgs(&.{ "render", "--from", "markdown" });
    const plain_out = try renderWith(allocator, plain, "---\ntitle: x\n---\n\n# Doc\n");
    defer allocator.free(plain_out);
    try testing.expect(std.mem.indexOf(u8, plain_out, "<hr") != null);

    // With explicit frontmatter, the fence is consumed.
    const fm = try parseArgs(&.{ "render", "--from", "markdown", "--frontmatter", "yaml" });
    const fm_out = try renderWith(allocator, fm, "---\ntitle: x\n---\n\n# Doc\n");
    defer allocator.free(fm_out);
    try testing.expect(std.mem.indexOf(u8, fm_out, "<h1>Doc</h1>") != null);
    try testing.expect(std.mem.indexOf(u8, fm_out, "<hr") == null);
}
