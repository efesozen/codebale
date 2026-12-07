//! Directory walk (sequential) and file loading (parallel).
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const ignore = @import("ignore.zig");
const tokens = @import("tokens.zig");
const redact = @import("redact.zig");

pub const Status = enum { text, binary, too_large, unreadable, is_output };

pub const File = struct {
    path: []const u8,
    content: []const u8 = "",
    tokens: usize = 0,
    status: Status = .text,
    /// Secrets replaced in `content`.
    redactions: []const redact.Redaction = &.{},
};

pub const Options = struct {
    include: []const []const u8 = &.{},
    exclude: []const []const u8 = &.{},
    use_gitignore: bool = true,
    use_default_excludes: bool = true,
    redact_secrets: bool = true,
    max_file_size: usize = 1024 * 1024,
    jobs: usize = 1,
    /// Inode of the file being written, so the output never packs itself.
    output_inode: ?Io.File.INode = null,
};

/// Noise for a model, or likely secrets. Matched case-insensitively, so the
/// patterns are written in lower case.
const default_excludes =
    \\.ds_store
    \\node_modules/
    \\.zig-cache/
    \\zig-out/
    \\package-lock.json
    \\pnpm-lock.yaml
    \\yarn.lock
    \\cargo.lock
    \\poetry.lock
    \\uv.lock
    \\go.sum
    \\*.min.js
    \\*.map
    \\.env
    \\.env.*
    \\*.env
    \\!.env.example
    \\!.env.sample
    \\!.env.template
    \\.envrc
    \\*.pem
    \\*.key
    \\*.p12
    \\*.pfx
    \\*.jks
    \\*.keystore
    \\*.kdbx
    \\id_rsa
    \\id_dsa
    \\id_ecdsa
    \\id_ed25519
    \\.npmrc
    \\.netrc
    \\.pypirc
    \\.git-credentials
    \\.htpasswd
    \\.aws/
    \\.kube/
    \\.ssh/
    \\.gnupg/
    \\**/.docker/config.json
    \\credentials.json
    \\service-account*.json
    \\*.tfstate
    \\*.tfstate.*
    \\*.tfvars
    \\secrets.json
    \\secrets.yaml
    \\secrets.yml
    \\secrets.toml
    \\
;

const Walker = struct {
    io: Io,
    arena: Allocator,
    options: *const Options,
    /// gitignore rules, relative to the repository root.
    git_rules: ignore.RuleSet = .{},
    /// Built-in and command line rules, relative to the packed root.
    user_rules: ignore.RuleSet = .{},
    default_rules: ignore.RuleSet = .{},
    /// Path of the packed root below the repository root, "" or ending in '/'.
    prefix: []const u8 = "",
    files: std.ArrayList(File) = .empty,
    unreadable_dirs: usize = 0,
    /// Lower-cased copy of the path being checked against `default_rules`.
    lower_buf: [4096]u8 = undefined,

    fn loadIgnore(w: *Walker, dir: Io.Dir, name: []const u8, base: []const u8) !void {
        const text = dir.readFileAlloc(w.io, name, w.arena, .limited(1 << 20)) catch |err| switch (err) {
            error.FileNotFound, error.NotDir => return,
            // Carrying on without the rules would pack files the user meant to exclude.
            else => {
                std.log.warn("cannot read {s}{s}: {t}", .{ base, name, err });
                return err;
            },
        };
        try w.git_rules.addFile(w.arena, base, text);
    }

    /// Loads rules that apply from above the packed root, up to the repository root.
    fn loadParents(w: *Walker, root: Io.Dir) !void {
        var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const len = try root.realPath(w.io, &buffer);
        const abs = try w.arena.dupe(u8, buffer[0..len]);

        var repo: []const u8 = abs;
        while (true) {
            const marker = try std.fs.path.join(w.arena, &.{ repo, ".git" });
            if (Io.Dir.cwd().access(w.io, marker, .{})) |_| break else |_| {}
            repo = std.fs.path.dirname(repo) orelse return;
        }
        if (repo.len < abs.len) {
            const prefix = try std.fmt.allocPrint(w.arena, "{s}/", .{abs[repo.len + 1 ..]});
            // realPath uses the native separator; rules and paths use '/'.
            if (std.fs.path.sep == '\\') std.mem.replaceScalar(u8, prefix, '\\', '/');
            w.prefix = prefix;
        }

        var repo_dir = try Io.Dir.cwd().openDir(w.io, repo, .{});
        defer repo_dir.close(w.io);
        try w.loadIgnore(repo_dir, ".git/info/exclude", "");

        var end: usize = 0;
        while (end < w.prefix.len) {
            const base = w.prefix[0..end];
            var dir = try repo_dir.openDir(w.io, if (base.len == 0) "." else base, .{});
            defer dir.close(w.io);
            try w.loadIgnore(dir, ".gitignore", base);
            end = std.mem.findScalarPos(u8, w.prefix, end, '/').? + 1;
        }
    }

    fn walk(w: *Walker, dir: Io.Dir, rel: []const u8) !void {
        const mark = w.git_rules.rules.items.len;
        defer w.git_rules.rules.shrinkRetainingCapacity(mark);

        const full_base = try std.mem.concat(w.arena, u8, &.{ w.prefix, rel });
        if (w.options.use_gitignore) try w.loadIgnore(dir, ".gitignore", full_base);
        try w.loadIgnore(dir, ".codebaleignore", full_base);

        var it = dir.iterate();
        while (try it.next(w.io)) |entry| {
            const is_dir = entry.kind == .directory;
            // Symlinks and special files are skipped.
            if (!is_dir and entry.kind != .file) continue;
            if (std.mem.eql(u8, entry.name, ".git")) continue;

            const path = try std.mem.concat(w.arena, u8, &.{ rel, entry.name });
            const full = try std.mem.concat(w.arena, u8, &.{ w.prefix, path });
            if (w.git_rules.isIgnored(full, is_dir)) continue;
            const lowered = if (path.len <= w.lower_buf.len) std.ascii.lowerString(w.lower_buf[0..path.len], path) else path;
            if (w.default_rules.isIgnored(lowered, is_dir)) continue;
            if (w.user_rules.isIgnored(path, is_dir)) continue;

            if (is_dir) {
                var child = dir.openDir(w.io, entry.name, .{ .iterate = true, .follow_symlinks = false }) catch |err| {
                    std.log.warn("cannot open {s}: {t}", .{ path, err });
                    w.unreadable_dirs += 1;
                    continue;
                };
                defer child.close(w.io);
                try w.walk(child, try std.mem.concat(w.arena, u8, &.{ path, "/" }));
            } else if (included(w.options.include, path)) {
                try w.files.append(w.arena, .{ .path = path });
            }
        }
    }
};

fn included(patterns: []const []const u8, path: []const u8) bool {
    if (patterns.len == 0) return true;
    for (patterns) |raw| {
        const rule = ignore.Rule.parse("", raw) orelse continue;
        if (rule.matches(path, std.fs.path.basenamePosix(path), false)) return true;
        // "src/" or "src" selects everything below that directory.
        var end: usize = 0;
        while (std.mem.findScalarPos(u8, path, end, '/')) |slash| : (end = slash + 1) {
            const dir = path[0..slash];
            if (rule.matches(dir, std.fs.path.basenamePosix(dir), true)) return true;
        }
    }
    return false;
}

const LoadJob = struct {
    io: Io,
    arena: Allocator,
    root: Io.Dir,
    options: *const Options,
    files: []File,
    next: std.atomic.Value(usize) = .init(0),
    out_of_memory: std.atomic.Value(bool) = .init(false),

    fn run(job: *LoadJob) void {
        while (true) {
            const i = job.next.fetchAdd(1, .monotonic);
            if (i >= job.files.len) return;
            job.load(&job.files[i]) catch |err| switch (err) {
                error.OutOfMemory => job.out_of_memory.store(true, .monotonic),
                error.StreamTooLong => job.files[i].status = .too_large,
                else => job.files[i].status = .unreadable,
            };
        }
    }

    fn load(job: *LoadJob, file: *File) !void {
        var handle = try job.root.openFile(job.io, file.path, .{});
        defer handle.close(job.io);
        const stat = try handle.stat(job.io);
        if (job.options.output_inode) |inode| {
            if (stat.inode == inode) {
                file.status = .is_output;
                return;
            }
        }
        if (stat.size > job.options.max_file_size) {
            file.status = .too_large;
            return;
        }
        var reader = handle.reader(job.io, &.{});
        const content = reader.interface.allocRemaining(job.arena, .limited(job.options.max_file_size +| 1)) catch |err| switch (err) {
            error.ReadFailed => return reader.err.?,
            else => |e| return e,
        };
        if (isBinary(content)) {
            file.status = .binary;
            return;
        }
        file.content = content;
        if (job.options.redact_secrets) {
            if (try redact.redact(job.arena, content)) |result| {
                file.content = result.content;
                file.redactions = result.redactions;
            }
        }
        file.tokens = tokens.estimate(file.content);
    }
};

pub fn isBinary(content: []const u8) bool {
    if (std.mem.findScalar(u8, content[0..@min(content.len, 8192)], 0) != null) return true;
    return !std.unicode.utf8ValidateSlice(content);
}

pub const Result = struct {
    /// Sorted by path.
    files: []File,
    unreadable_dirs: usize,
};

/// `arena` must be thread-safe; everything returned lives in it.
pub fn scan(io: Io, arena: Allocator, root: Io.Dir, options: Options) !Result {
    var walker: Walker = .{ .io = io, .arena = arena, .options = &options };
    if (options.use_default_excludes) try walker.default_rules.addFile(arena, "", default_excludes);
    for (options.exclude) |pattern| {
        if (ignore.Rule.parse("", pattern)) |rule| try walker.user_rules.rules.append(arena, rule);
    }
    if (options.use_gitignore) try walker.loadParents(root);
    try walker.walk(root, "");

    std.mem.sort(File, walker.files.items, {}, lessThan);

    var job: LoadJob = .{
        .io = io,
        .arena = arena,
        .root = root,
        .options = &options,
        .files = walker.files.items,
    };
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (1..@max(options.jobs, 1)) |_| group.async(io, LoadJob.run, .{&job});
    job.run();
    try group.await(io);
    if (job.out_of_memory.load(.monotonic)) return error.OutOfMemory;

    return .{ .files = walker.files.items, .unreadable_dirs = walker.unreadable_dirs };
}

fn lessThan(_: void, a: File, b: File) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

test "include patterns" {
    const expect = std.testing.expect;
    try expect(included(&.{"*.zig"}, "src/main.zig"));
    try expect(included(&.{"src/"}, "src/a/b.txt"));
    try expect(included(&.{"src/**/*.zig"}, "src/main.zig"));
    try expect(!included(&.{"src/"}, "docs/a.md"));
}

test "binary detection" {
    try std.testing.expect(isBinary("a\x00b"));
    try std.testing.expect(isBinary("\xff\xfe"));
    try std.testing.expect(!isBinary("merhaba dünya"));
}

test "scan honours nested gitignore and parent repository rules" {
    const io = std.testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "repo/.git");
    try tmp.dir.createDirPath(io, "repo/pkg/out");
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/.gitignore", .data = "*.tmp\n/pkg/secret.txt\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/pkg/.gitignore", .data = "out/\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/pkg/a.tmp", .data = "x" });
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/pkg/secret.txt", .data = "x" });
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/pkg/out/o.txt", .data = "x" });
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/pkg/keep.txt", .data = "hello" });

    var root = try tmp.dir.openDir(io, "repo/pkg", .{ .iterate = true });
    defer root.close(io);
    const result = try scan(io, arena_state.allocator(), root, .{});

    try std.testing.expectEqual(2, result.files.len);
    try std.testing.expectEqualStrings(".gitignore", result.files[0].path);
    try std.testing.expectEqualStrings("keep.txt", result.files[1].path);
    try std.testing.expectEqualStrings("hello", result.files[1].content);
}

fn writeTree(tmp: *std.testing.TmpDir, names: []const []const u8) !void {
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "repo/.git");
    for (names) |name| {
        const path = try std.fmt.allocPrint(std.testing.allocator, "repo/{s}", .{name});
        defer std.testing.allocator.free(path);
        if (std.fs.path.dirname(path)) |parent| try tmp.dir.createDirPath(io, parent);
        try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "x" });
    }
}

test "default excludes cover common secrets whatever their case" {
    const io = std.testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const secret = [_][]const u8{
        ".env",             ".ENV",                 ".env.local",        "prod.env",              ".envrc",
        ".npmrc",           ".netrc",               ".pypirc",           ".git-credentials",      "id_rsa",
        "ID_RSA",           "id_ecdsa",             "cert.p12",          "cert.pfx",              "store.jks",
        "SERVER.PEM",       "server.key",           ".aws/credentials",  ".ssh/config",           ".kube/config",
        "credentials.json", "service-account.json", "terraform.tfstate", "a/b/Node_Modules/x.js", "sub/.docker/config.json",
        "secrets.yaml",     ".htpasswd",
    };
    const keep = [_][]const u8{ ".env.example", "README.md", "src/main.zig", "src/secrets.rs", "docs/aws.md" };
    try writeTree(&tmp, &secret);
    try writeTree(&tmp, &keep);

    var root = try tmp.dir.openDir(io, "repo", .{ .iterate = true });
    defer root.close(io);
    const result = try scan(io, arena_state.allocator(), root, .{});
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(std.testing.allocator);
    for (result.files) |file| try names.append(std.testing.allocator, file.path);
    const expected = [_][]const u8{ ".env.example", "README.md", "docs/aws.md", "src/main.zig", "src/secrets.rs" };
    try std.testing.expectEqual(expected.len, names.items.len);
    for (expected, names.items) |want, got| try std.testing.expectEqualStrings(want, got);
}

test "an unreadable ignore file stops the scan instead of packing everything" {
    const io = std.testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "repo/.git");
    const big = try std.testing.allocator.alloc(u8, (1 << 20) + 16);
    defer std.testing.allocator.free(big);
    @memset(big, '#');
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/.gitignore", .data = big });
    try tmp.dir.writeFile(io, .{ .sub_path = "repo/private.txt", .data = "x" });

    var root = try tmp.dir.openDir(io, "repo", .{ .iterate = true });
    defer root.close(io);
    try std.testing.expectError(error.StreamTooLong, scan(io, arena_state.allocator(), root, .{}));
}

test "the largest possible size limit does not overflow" {
    const io = std.testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "hello" });
    const result = try scan(io, arena_state.allocator(), tmp.dir, .{ .use_gitignore = false, .max_file_size = std.math.maxInt(usize) });
    try std.testing.expectEqual(1, result.files.len);
    try std.testing.expectEqual(.text, result.files[0].status);
}
