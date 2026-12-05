//! Token budgeting and output formats.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const scan = @import("scan.zig");
const tokens = @import("tokens.zig");

pub const Format = enum { xml, markdown, plain };

pub const Plan = struct {
    /// Parallel to the file list: whether the content goes into the output.
    included: []bool,
    file_count: usize,
    omitted_count: usize,
    /// Estimate for the whole output, wrappers and file list included.
    total_tokens: usize,
};

/// Manifests and READMEs first, then shallow files, so a tight budget keeps the overview.
fn priority(path: []const u8) usize {
    const important = [_][]const u8{
        "README.md",      "AGENTS.md", "CLAUDE.md", "package.json",  "Cargo.toml",
        "pyproject.toml", "go.mod",    "build.zig", "build.zig.zon",
    };
    const name = std.fs.path.basenamePosix(path);
    const depth = std.mem.countScalar(u8, path, '/');
    for (important) |candidate| {
        if (std.ascii.eqlIgnoreCase(name, candidate)) return depth;
    }
    return 1000 + depth;
}

fn byPriority(files: []const scan.File, a: usize, b: usize) bool {
    const pa = priority(files[a].path);
    const pb = priority(files[b].path);
    if (pa != pb) return pa < pb;
    return a < b;
}

pub const PlanError = error{BudgetTooSmall} || Allocator.Error;

pub fn plan(gpa: Allocator, files: []const scan.File, format: Format, budget: ?usize) PlanError!Plan {
    const included = try gpa.alloc(bool, files.len);
    errdefer gpa.free(included);
    @memset(included, false);

    // Fixed cost: header plus one list line per text file.
    var total: usize = 40;
    var order: std.ArrayList(usize) = .empty;
    defer order.deinit(gpa);
    for (files, 0..) |file, i| {
        if (file.status != .text) continue;
        total += tokens.estimate(file.path) + 4;
        try order.append(gpa, i);
    }
    if (budget) |limit| if (total > limit) return error.BudgetTooSmall;

    std.mem.sort(usize, order.items, files, byPriority);
    var count: usize = 0;
    for (order.items) |i| {
        const wrapper: usize = 2 * tokens.estimate(files[i].path) + if (format == .plain) @as(usize, 8) else 14;
        const cost = files[i].tokens + wrapper;
        if (budget) |limit| if (total + cost > limit) continue;
        total += cost;
        included[i] = true;
        count += 1;
    }
    return .{
        .included = included,
        .file_count = count,
        .omitted_count = order.items.len - count,
        .total_tokens = total,
    };
}

pub fn write(w: *Io.Writer, files: []const scan.File, p: Plan, format: Format) Io.Writer.Error!void {
    switch (format) {
        .xml => try w.writeAll("<repository>\n<files_list>\n"),
        .markdown => try w.writeAll("# Repository\n\n## Files\n\n```\n"),
        .plain => try w.writeAll("FILES\n"),
    }
    for (files, p.included) |file, in| {
        if (file.status != .text) continue;
        try w.print("{s}{s}\n", .{ file.path, if (in) "" else " (omitted: token budget)" });
    }
    switch (format) {
        .xml => try w.writeAll("</files_list>\n"),
        .markdown => try w.writeAll("```\n"),
        .plain => {},
    }

    for (files, p.included) |file, in| {
        if (!in) continue;
        const newline: []const u8 = if (file.content.len == 0 or file.content[file.content.len - 1] == '\n') "" else "\n";
        switch (format) {
            .xml => {
                try w.writeAll("<file path=\"");
                try writeAttribute(w, file.path);
                try w.print("\">\n{s}{s}</file>\n", .{ file.content, newline });
            },
            .markdown => {
                const fence = @max(3, longestRun(file.content, '`') + 1);
                try w.print("\n## {s}\n\n", .{file.path});
                try w.splatByteAll('`', fence);
                try w.print("{s}\n{s}{s}", .{ extension(file.path), file.content, newline });
                try w.splatByteAll('`', fence);
                try w.writeByte('\n');
            },
            .plain => try w.print("\n===== {s} =====\n{s}{s}", .{ file.path, file.content, newline }),
        }
    }
    if (format == .xml) try w.writeAll("</repository>\n");
}

/// File contents are written verbatim; only the path attribute is escaped.
fn writeAttribute(w: *Io.Writer, value: []const u8) Io.Writer.Error!void {
    for (value) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(c),
    };
}

fn extension(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    return if (ext.len > 1) ext[1..] else "";
}

fn longestRun(text: []const u8, needle: u8) usize {
    var best: usize = 0;
    var run: usize = 0;
    for (text) |c| {
        run = if (c == needle) run + 1 else 0;
        best = @max(best, run);
    }
    return best;
}

test "budget omits what does not fit and keeps the README" {
    const gpa = std.testing.allocator;
    const files = [_]scan.File{
        .{ .path = "a/big.txt", .tokens = 500 },
        .{ .path = "README.md", .tokens = 50 },
        .{ .path = "logo.png", .status = .binary },
    };
    const p = try plan(gpa, &files, .xml, 200);
    defer gpa.free(p.included);
    try std.testing.expectEqualSlices(bool, &.{ false, true, false }, p.included);
    try std.testing.expectEqual(1, p.omitted_count);
    try std.testing.expect(p.total_tokens <= 200);
    try std.testing.expectError(error.BudgetTooSmall, plan(gpa, &files, .xml, 10));
}

test "markdown fence outgrows backticks in content" {
    const gpa = std.testing.allocator;
    const files = [_]scan.File{.{ .path = "x.md", .content = "```js\n```" }};
    const p = try plan(gpa, &files, .markdown, null);
    defer gpa.free(p.included);
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try write(&out.writer, &files, p, .markdown);
    try std.testing.expect(std.mem.endsWith(u8, out.written(), "````md\n```js\n```\n````\n"));
}
