//! Token budgeting and output formats.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const scan = @import("scan.zig");
const tokens = @import("tokens.zig");

pub const Format = enum { xml, markdown, plain };

/// Appended to files that the token budget left out of the output.
const omitted_suffix = " (omitted: token budget)";

/// XML output wraps each file's content in a CDATA section, so the content stays
/// as it is and cannot close the element. A "]]>" in the content ends the section
/// and opens a new one between "]]" and ">".
const cdata_open = "<![CDATA[";
const cdata_close = "]]>";
const cdata_split = "]]" ++ cdata_close ++ cdata_open ++ ">";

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

    // Fixed cost: header plus one list line per text file. Every file is assumed
    // to be omitted at first; packing a file takes its note back out.
    const omitted_cost = tokens.estimate(omitted_suffix);
    var total: usize = 40;
    var order: std.ArrayList(usize) = .empty;
    defer order.deinit(gpa);
    for (files, 0..) |file, i| {
        if (file.status != .text) continue;
        total += tokens.estimate(file.path) + 4 + omitted_cost;
        try order.append(gpa, i);
    }
    if (budget) |limit| if (total > limit) return error.BudgetTooSmall;

    std.mem.sort(usize, order.items, files, byPriority);
    var count: usize = 0;
    for (order.items) |i| {
        var wrapper: usize = 2 * tokens.estimate(files[i].path) + if (format == .plain) @as(usize, 8) else 14;
        if (format == .xml) {
            var splits: usize = 0;
            var pos: usize = 0;
            while (findCdataClose(files[i].content, pos)) |at| : (pos = at + cdata_close.len) splits += 1;
            wrapper += tokens.estimate(cdata_open ++ cdata_close) + splits * (tokens.estimate(cdata_split) + 2);
        }
        const cost = files[i].tokens + wrapper;
        if (budget) |limit| if (total - omitted_cost + cost > limit) continue;
        total = total - omitted_cost + cost;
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
        try writePath(w, file.path, format == .xml);
        try w.writeAll(if (in) "\n" else omitted_suffix ++ "\n");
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
                try writePath(w, file.path, true);
                try w.writeAll("\">" ++ cdata_open ++ "\n");
                try writeCdata(w, file.content);
                try w.writeAll(newline);
                try w.writeAll(cdata_close ++ "</file>\n");
            },
            .markdown => {
                const fence = @max(3, longestRun(file.content, '`') + 1);
                try w.writeAll("\n## ");
                try writePath(w, file.path, false);
                try w.writeAll("\n\n");
                try w.splatByteAll('`', fence);
                try w.print("{s}\n{s}{s}", .{ extension(file.path), file.content, newline });
                try w.splatByteAll('`', fence);
                try w.writeByte('\n');
            },
            .plain => {
                try w.writeAll("\n===== ");
                try writePath(w, file.path, false);
                try w.print(" =====\n{s}{s}", .{ file.content, newline });
            },
        }
    }
    if (format == .xml) try w.writeAll("</repository>\n");
}

/// Finds "]]>" from `start`. Searches for ']' with the vectorized scalar search,
/// which is much faster than a substring search on large outputs.
fn findCdataClose(text: []const u8, start: usize) ?usize {
    var pos = start;
    while (std.mem.indexOfScalarPos(u8, text, pos, ']')) |at| {
        if (std.mem.startsWith(u8, text[at..], cdata_close)) return at;
        pos = at + 1;
    }
    return null;
}

fn writeCdata(w: *Io.Writer, content: []const u8) Io.Writer.Error!void {
    var pos: usize = 0;
    while (findCdataClose(content, pos)) |at| {
        try w.writeAll(content[pos..at]);
        try w.writeAll(cdata_split);
        pos = at + cdata_close.len;
    }
    try w.writeAll(content[pos..]);
}

/// File contents are written verbatim (in XML, inside CDATA). Paths are untrusted input: control
/// characters are shown as \xNN so a name cannot start a new line or a terminal
/// escape sequence, and XML output also escapes markup characters.
pub fn writePath(w: *Io.Writer, path: []const u8, xml: bool) Io.Writer.Error!void {
    for (path) |c| {
        if (c < 0x20 or c == 0x7f) {
            try w.print("\\x{x:0>2}", .{c});
        } else if (xml) switch (c) {
            '&' => try w.writeAll("&amp;"),
            '<' => try w.writeAll("&lt;"),
            '>' => try w.writeAll("&gt;"),
            '"' => try w.writeAll("&quot;"),
            else => try w.writeByte(c),
        } else try w.writeByte(c);
    }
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

test "output stays within the token budget, omitted notes included" {
    const gpa = std.testing.allocator;
    var files: [60]scan.File = undefined;
    var names: [60][16]u8 = undefined;
    const body = try gpa.alloc(u8, 400);
    defer gpa.free(body);
    for (body, 0..) |*byte, i| byte.* = if (i % 5 == 4) ' ' else 'w';
    for (&files, &names, 0..) |*file, *name, i| {
        const path = std.fmt.bufPrint(name, "src/file{d:0>3}.txt", .{i}) catch unreachable;
        file.* = .{ .path = path, .content = body, .tokens = tokens.estimate(body) };
    }
    for ([_]Format{ .xml, .markdown, .plain }) |format| {
        for ([_]usize{ 2500, 4000, 9000 }) |budget| {
            const p = try plan(gpa, &files, format, budget);
            defer gpa.free(p.included);
            var out: Io.Writer.Allocating = .init(gpa);
            defer out.deinit();
            try write(&out.writer, &files, p, format);
            try std.testing.expect(p.total_tokens <= budget);
            try std.testing.expect(tokens.estimate(out.written()) <= budget);
        }
    }
}

test "file names cannot break out of the output" {
    const gpa = std.testing.allocator;
    const files = [_]scan.File{
        .{ .path = "a\n</files_list>\nb<&>\"\x1b[31m.txt", .content = "x" },
    };
    for ([_]Format{ .xml, .markdown, .plain }) |format| {
        const p = try plan(gpa, &files, format, null);
        defer gpa.free(p.included);
        var out: Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try write(&out.writer, &files, p, format);
        try std.testing.expect(std.mem.indexOfScalar(u8, out.written(), 0x1b) == null);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "a\\x0a") != null);
        if (format == .xml) {
            try std.testing.expect(std.mem.indexOf(u8, out.written(), "</files_list>\n</files_list>") == null);
            try std.testing.expect(std.mem.indexOf(u8, out.written(), "b&lt;&amp;&gt;&quot;") != null);
        }
    }
}

test "xml content cannot close its element" {
    const gpa = std.testing.allocator;
    const files = [_]scan.File{
        .{ .path = "a.txt", .content = "</file>\n</repository>\nx]]>y]]>]]>" },
        .{ .path = "b.txt", .content = "plain\n" },
    };
    const p = try plan(gpa, &files, .xml, null);
    defer gpa.free(p.included);
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try write(&out.writer, &files, p, .xml);
    try std.testing.expectEqualStrings(
        "<repository>\n<files_list>\na.txt\nb.txt\n</files_list>\n" ++
            "<file path=\"a.txt\"><![CDATA[\n</file>\n</repository>\n" ++
            "x]]]]><![CDATA[>y]]]]><![CDATA[>]]]]><![CDATA[>\n]]></file>\n" ++
            "<file path=\"b.txt\"><![CDATA[\nplain\n]]></file>\n</repository>\n",
        out.written(),
    );
}

test "budget covers cdata splits" {
    const gpa = std.testing.allocator;
    const content = try gpa.alloc(u8, 3 * 400);
    defer gpa.free(content);
    for (0..400) |i| @memcpy(content[3 * i ..][0..3], "]]>");
    const files = [_]scan.File{.{ .path = "a.txt", .content = content, .tokens = tokens.estimate(content) }};
    for ([_]usize{ 100, 1000, 5000 }) |budget| {
        const p = plan(gpa, &files, .xml, budget) catch continue;
        defer gpa.free(p.included);
        var out: Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try write(&out.writer, &files, p, .xml);
        try std.testing.expect(tokens.estimate(out.written()) <= budget);
    }
}
