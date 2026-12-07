const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const scan = @import("scan.zig");
const pack = @import("pack.zig");
const version = @import("build_options").version;

const usage =
    \\codebale - pack a codebase into one prompt-ready file
    \\
    \\Usage: codebale [options] [directory]
    \\
    \\  -o, --output <file>       write to a file instead of stdout
    \\  -f, --format <fmt>        xml (default), markdown, plain
    \\  -t, --max-tokens <n>      token budget (estimated); accepts 32000 or 32k
    \\  -i, --include <glob>      only pack matching paths (repeatable)
    \\  -e, --exclude <glob>      skip matching paths (repeatable)
    \\      --max-file-size <n>   skip larger files, in bytes (default 1048576)
    \\      --no-gitignore        do not apply .gitignore rules
    \\      --no-default-excludes also pack lock files, node_modules, .env, keys
    \\      --no-redact           keep API keys and private keys found in file contents
    \\      --top <n>             report the n largest files
    \\      --list                print file token counts, pack nothing
    \\  -j, --jobs <n>            reader tasks (default: CPU count)
    \\  -q, --quiet               no summary on stderr
    \\  -h, --help                show this help
    \\  -V, --version             show the version
    \\
;

const Config = struct {
    root: []const u8 = ".",
    output: ?[]const u8 = null,
    format: pack.Format = .xml,
    max_tokens: ?usize = null,
    max_file_size: usize = 1024 * 1024,
    include: std.ArrayList([]const u8) = .empty,
    exclude: std.ArrayList([]const u8) = .empty,
    use_gitignore: bool = true,
    use_default_excludes: bool = true,
    redact_secrets: bool = true,
    top: usize = 0,
    list: bool = false,
    jobs: ?usize = null,
    quiet: bool = false,
    help: bool = false,
    version: bool = false,
};

const ArgError = error{ UnknownOption, MissingValue, InvalidValue, TooManyArguments } || Allocator.Error;

const Option = enum { output, format, max_tokens, include, exclude, max_file_size, no_gitignore, no_default_excludes, no_redact, top, list, jobs, quiet, help, version };

const option_names = std.StaticStringMap(Option).initComptime(.{
    .{ "-o", .output },                                 .{ "--output", .output },
    .{ "-f", .format },                                 .{ "--format", .format },
    .{ "-t", .max_tokens },                             .{ "--max-tokens", .max_tokens },
    .{ "-i", .include },                                .{ "--include", .include },
    .{ "-e", .exclude },                                .{ "--exclude", .exclude },
    .{ "-j", .jobs },                                   .{ "--jobs", .jobs },
    .{ "-q", .quiet },                                  .{ "--quiet", .quiet },
    .{ "-h", .help },                                   .{ "--help", .help },
    .{ "-V", .version },                                .{ "--version", .version },
    .{ "--top", .top },                                 .{ "--list", .list },
    .{ "--max-file-size", .max_file_size },             .{ "--no-gitignore", .no_gitignore },
    .{ "--no-default-excludes", .no_default_excludes }, .{ "--no-redact", .no_redact },
});

/// On error, `culprit` names the offending argument.
fn parseArgs(arena: Allocator, args: []const []const u8, culprit: *[]const u8) ArgError!Config {
    var config: Config = .{};
    var has_root = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        culprit.* = arg;
        if (arg.len == 0 or arg[0] != '-') {
            if (has_root) return error.TooManyArguments;
            config.root = arg;
            has_root = true;
            continue;
        }
        const option = option_names.get(arg) orelse return error.UnknownOption;
        switch (option) {
            .no_gitignore => config.use_gitignore = false,
            .no_default_excludes => config.use_default_excludes = false,
            .no_redact => config.redact_secrets = false,
            .list => config.list = true,
            .quiet => config.quiet = true,
            .help => config.help = true,
            .version => config.version = true,
            else => {
                i += 1;
                if (i >= args.len) return error.MissingValue;
                const value = args[i];
                switch (option) {
                    .output => config.output = value,
                    .format => config.format = std.meta.stringToEnum(pack.Format, value) orelse return error.InvalidValue,
                    .max_tokens => config.max_tokens = try parseCount(value),
                    .max_file_size => config.max_file_size = try parseCount(value),
                    .top => config.top = try parseCount(value),
                    .jobs => {
                        const n = try parseCount(value);
                        if (n == 0) return error.InvalidValue;
                        config.jobs = n;
                    },
                    // Patterns select; negation is not supported and would otherwise act as a plain match.
                    .include => {
                        if (value.len > 0 and value[0] == '!') return error.InvalidValue;
                        try config.include.append(arena, value);
                    },
                    .exclude => try config.exclude.append(arena, value),
                    else => unreachable,
                }
            },
        }
    }
    return config;
}

fn parseCount(text: []const u8) error{InvalidValue}!usize {
    if (text.len == 0) return error.InvalidValue;
    const kilo = std.ascii.toLower(text[text.len - 1]) == 'k';
    const digits = if (kilo) text[0 .. text.len - 1] else text;
    const n = std.fmt.parseInt(usize, digits, 10) catch return error.InvalidValue;
    return std.math.mul(usize, n, if (kilo) 1000 else 1) catch error.InvalidValue;
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    const args = try arena.alloc([]const u8, argv.len - 1);
    for (args, argv[1..]) |*slot, arg| slot.* = arg;

    var culprit: []const u8 = "";
    const config = parseArgs(arena, args, &culprit) catch |err| {
        std.log.err("{t}: {s} (see --help)", .{ err, culprit });
        return 2;
    };

    var stdout_buffer: [64 * 1024]u8 = undefined;
    var stdout: Io.File.Writer = .initStreaming(.stdout(), io, &stdout_buffer);

    if (config.help) {
        try stdout.interface.writeAll(usage);
        try stdout.interface.flush();
        return 0;
    }

    if (config.version) {
        try stdout.interface.print("codebale {s}\n", .{version});
        try stdout.interface.flush();
        return 0;
    }

    run(io, arena, config, &stdout) catch |err| switch (err) {
        error.BudgetTooSmall => {
            std.log.err("--max-tokens is too small to hold even the file list; narrow with --include", .{});
            return 1;
        },
        error.StreamTooLong => {
            std.log.err("an ignore file is larger than 1 MiB and was not read; refusing to pack without its rules", .{});
            return 1;
        },
        else => {
            std.log.err("{t}", .{err});
            return 1;
        },
    };
    return 0;
}

fn run(io: Io, arena: Allocator, config: Config, stdout: *Io.File.Writer) !void {
    var root = Io.Dir.cwd().openDir(io, config.root, .{ .iterate = true }) catch |err| {
        std.log.err("cannot open directory {s}", .{config.root});
        return err;
    };
    defer root.close(io);

    // Identify the destination before scanning so it is never packed into itself.
    const output_inode: ?Io.File.INode = if (config.output) |path|
        if (Io.Dir.cwd().statFile(io, path, .{})) |stat| stat.inode else |_| null
    else blk: {
        const stat = Io.File.stdout().stat(io) catch break :blk null;
        break :blk if (stat.kind == .file) stat.inode else null;
    };

    const result = try scan.scan(io, arena, root, .{
        .include = config.include.items,
        .exclude = config.exclude.items,
        .use_gitignore = config.use_gitignore,
        .use_default_excludes = config.use_default_excludes,
        .redact_secrets = config.redact_secrets,
        .max_file_size = config.max_file_size,
        .jobs = config.jobs orelse (std.Thread.getCpuCount() catch 1),
        .output_inode = output_inode,
    });
    const plan = try pack.plan(arena, result.files, config.format, config.max_tokens);

    if (config.list) {
        listFiles(&stdout.interface, result.files, plan.included) catch return ignoreBrokenPipe(stdout.err.?);
    } else if (config.output) |path| {
        var file = Io.Dir.cwd().createFile(io, path, .{}) catch |err| {
            std.log.err("cannot create {s}", .{path});
            return err;
        };
        defer file.close(io);
        var buffer: [64 * 1024]u8 = undefined;
        var writer: Io.File.Writer = .initStreaming(file, io, &buffer);
        pack.write(&writer.interface, result.files, plan, config.format) catch return writer.err.?;
        writer.interface.flush() catch return writer.err.?;
    } else {
        pack.write(&stdout.interface, result.files, plan, config.format) catch return ignoreBrokenPipe(stdout.err.?);
        stdout.interface.flush() catch return ignoreBrokenPipe(stdout.err.?);
    }

    if (!config.quiet) try summarize(io, arena, config, result, plan);
}

fn listFiles(w: *Io.Writer, files: []const scan.File, included: []const bool) Io.Writer.Error!void {
    for (files, included) |file, in| {
        if (file.status != .text) continue;
        try w.print("{d:>8} {s} ", .{ file.tokens, if (in) " " else "-" });
        try pack.writePath(w, file.path, false);
        try w.writeByte('\n');
    }
    try w.flush();
}

/// `codebale | head` is not a failure.
fn ignoreBrokenPipe(err: Io.File.Writer.Error) Io.File.Writer.Error!void {
    if (err != error.BrokenPipe) return err;
}

fn summarize(io: Io, arena: Allocator, config: Config, result: scan.Result, plan: pack.Plan) !void {
    var buffer: [4096]u8 = undefined;
    var writer: Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    const w = &writer.interface;

    var counts = std.enums.EnumArray(scan.Status, usize).initFill(0);
    for (result.files) |file| counts.getPtr(file.status).* += 1;

    var secrets: usize = 0;
    var secret_files: usize = 0;
    for (result.files) |file| {
        if (file.redactions.len == 0) continue;
        secrets += file.redactions.len;
        secret_files += 1;
        for (file.redactions) |r| {
            try w.print("redacted {s}: ", .{r.kind});
            try pack.writePath(w, file.path, false);
            try w.print(":{d}\n", .{r.line});
        }
    }

    try w.print("packed {d} files, ~{d} tokens (estimate)\n", .{ plan.file_count, plan.total_tokens });
    if (secrets > 0) try w.print("redacted secrets: {d} in {d} files\n", .{ secrets, secret_files });
    if (plan.omitted_count > 0) try w.print("omitted by budget: {d}\n", .{plan.omitted_count});
    const skipped = [_]struct { scan.Status, []const u8 }{
        .{ .binary, "binary" }, .{ .too_large, "too large" }, .{ .unreadable, "unreadable" },
    };
    for (skipped) |entry| {
        if (counts.get(entry[0]) > 0) try w.print("skipped {s}: {d}\n", .{ entry[1], counts.get(entry[0]) });
    }
    if (result.unreadable_dirs > 0) try w.print("unreadable directories: {d}\n", .{result.unreadable_dirs});

    if (config.top > 0) {
        const sorted = try arena.dupe(scan.File, result.files);
        std.mem.sort(scan.File, sorted, {}, moreTokens);
        try w.writeAll("largest files:\n");
        for (sorted[0..@min(config.top, sorted.len)]) |file| {
            try w.print("{d:>8}  ", .{file.tokens});
            try pack.writePath(w, file.path, false);
            try w.writeByte('\n');
        }
    }
    try w.flush();
}

fn moreTokens(_: void, a: scan.File, b: scan.File) bool {
    return a.tokens > b.tokens;
}

test "argument parsing" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var culprit: []const u8 = "";
    const config = try parseArgs(arena, &.{ "-t", "32k", "-i", "*.zig", "src", "--list" }, &culprit);
    try std.testing.expectEqual(32000, config.max_tokens.?);
    try std.testing.expectEqualStrings("src", config.root);
    try std.testing.expect(config.list);
    try std.testing.expectError(error.UnknownOption, parseArgs(arena, &.{"--nope"}, &culprit));
    try std.testing.expectError(error.MissingValue, parseArgs(arena, &.{"-o"}, &culprit));
    try std.testing.expectError(error.InvalidValue, parseArgs(arena, &.{ "-t", "abc" }, &culprit));
    try std.testing.expectError(error.InvalidValue, parseArgs(arena, &.{ "-i", "!a.txt" }, &culprit));
    try std.testing.expectError(error.InvalidValue, parseArgs(arena, &.{ "-j", "0" }, &culprit));
    try std.testing.expectEqual(std.math.maxInt(usize), (try parseArgs(arena, &.{ "--max-file-size", "18446744073709551615" }, &culprit)).max_file_size);
}

test {
    _ = scan;
    _ = pack;
    _ = @import("ignore.zig");
    _ = @import("tokens.zig");
    _ = @import("redact.zig");
}
