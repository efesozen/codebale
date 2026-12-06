//! gitignore-compatible pattern matching.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Rule = struct {
    /// Directory the rule is relative to: "" or a path ending in '/'.
    base: []const u8,
    pattern: []const u8,
    negated: bool,
    dir_only: bool,
    /// Matched against the whole path below `base`, not just the file name.
    anchored: bool,

    pub fn parse(base: []const u8, raw: []const u8) ?Rule {
        var line = std.mem.trimEnd(u8, raw, "\r");
        while (line.len > 0 and line[line.len - 1] == ' ' and
            !(line.len > 1 and line[line.len - 2] == '\\'))
        {
            line = line[0 .. line.len - 1];
        }
        if (line.len == 0 or line[0] == '#') return null;

        const negated = line[0] == '!';
        if (negated) line = line[1..];
        const dir_only = line.len > 0 and line[line.len - 1] == '/';
        if (dir_only) line = line[0 .. line.len - 1];
        var anchored = std.mem.findScalar(u8, line, '/') != null;
        if (line.len > 0 and line[0] == '/') line = line[1..];
        // "**/name" is the same as the unanchored "name".
        if (std.mem.startsWith(u8, line, "**/") and
            std.mem.findScalar(u8, line[3..], '/') == null)
        {
            line = line[3..];
            anchored = false;
        }
        if (line.len == 0) return null;
        return .{
            .base = base,
            .pattern = line,
            .negated = negated,
            .dir_only = dir_only,
            .anchored = anchored,
        };
    }

    pub fn matches(rule: Rule, path: []const u8, name: []const u8, is_dir: bool) bool {
        if (rule.dir_only and !is_dir) return false;
        if (!std.mem.startsWith(u8, path, rule.base)) return false;
        if (!rule.anchored) return matchSegment(rule.pattern, name);
        return matchPath(rule.pattern, path[rule.base.len..]);
    }
};

/// Rules in increasing priority: the last matching rule wins.
pub const RuleSet = struct {
    rules: std.ArrayList(Rule) = .empty,

    /// `text` and `base` must outlive the set.
    pub fn addFile(set: *RuleSet, gpa: Allocator, base: []const u8, text: []const u8) Allocator.Error!void {
        // git skips a UTF-8 byte order mark; without this the first rule never matches.
        const body = if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) text[3..] else text;
        var lines = std.mem.splitScalar(u8, body, '\n');
        while (lines.next()) |line| {
            if (Rule.parse(base, line)) |rule| try set.rules.append(gpa, rule);
        }
    }

    pub fn isIgnored(set: *const RuleSet, path: []const u8, is_dir: bool) bool {
        const name = std.fs.path.basenamePosix(path);
        var i = set.rules.items.len;
        while (i > 0) {
            i -= 1;
            const rule = set.rules.items[i];
            if (rule.matches(path, name, is_dir)) return !rule.negated;
        }
        return false;
    }
};

/// Matches a '/'-separated pattern, where a "**" segment spans directories.
pub fn matchPath(pattern: []const u8, path: []const u8) bool {
    const p_end = std.mem.findScalar(u8, pattern, '/');
    const head = pattern[0 .. p_end orelse pattern.len];

    if (std.mem.eql(u8, head, "**")) {
        // A trailing "**" matches everything inside, but not the directory itself.
        const rest = pattern[(p_end orelse return path.len > 0) + 1 ..];
        var tail = path;
        while (true) {
            if (matchPath(rest, tail)) return true;
            const slash = std.mem.findScalar(u8, tail, '/') orelse return false;
            tail = tail[slash + 1 ..];
        }
    }

    const s_end = std.mem.findScalar(u8, path, '/');
    if (!matchSegment(head, path[0 .. s_end orelse path.len])) return false;
    if (p_end == null or s_end == null) return p_end == null and s_end == null;
    return matchPath(pattern[p_end.? + 1 ..], path[s_end.? + 1 ..]);
}

/// fnmatch for one path segment: '*', '?', '[...]' and '\' escapes.
pub fn matchSegment(pattern: []const u8, text: []const u8) bool {
    var p: usize = 0;
    var t: usize = 0;
    var star: ?usize = null;
    var star_t: usize = 0;
    while (t < text.len) {
        if (p < pattern.len) {
            if (pattern[p] == '*') {
                star = p;
                star_t = t;
                p += 1;
                continue;
            }
            if (matchOne(pattern[p..], text[t])) |used| {
                p += used;
                t += 1;
                continue;
            }
        }
        p = (star orelse return false) + 1;
        star_t += 1;
        t = star_t;
    }
    while (p < pattern.len and pattern[p] == '*') p += 1;
    return p == pattern.len;
}

/// Returns the number of pattern bytes consumed if `c` matches.
fn matchOne(pattern: []const u8, c: u8) ?usize {
    switch (pattern[0]) {
        '?' => return 1,
        '\\' => {
            if (pattern.len < 2) return null;
            return if (pattern[1] == c) 2 else null;
        },
        '[' => {
            var i: usize = 1;
            const invert = i < pattern.len and (pattern[i] == '!' or pattern[i] == '^');
            if (invert) i += 1;
            var found = false;
            var first = true;
            while (i < pattern.len and (first or pattern[i] != ']')) : (first = false) {
                if (pattern[i] == '[' and i + 1 < pattern.len and pattern[i + 1] == ':') {
                    if (std.mem.findPos(u8, pattern, i + 2, ":]")) |end| {
                        if (inClass(pattern[i + 2 .. end], c)) found = true;
                        i = end + 2;
                        continue;
                    }
                }
                if (i + 2 < pattern.len and pattern[i + 1] == '-' and pattern[i + 2] != ']') {
                    if (c >= pattern[i] and c <= pattern[i + 2]) found = true;
                    i += 3;
                } else {
                    if (c == pattern[i]) found = true;
                    i += 1;
                }
            }
            if (i >= pattern.len) return if (c == '[') 1 else null;
            return if (found != invert) i + 1 else null;
        },
        else => return if (pattern[0] == c) 1 else null,
    }
}

/// POSIX character classes such as `[[:alpha:]]`. Unknown names match nothing.
fn inClass(name: []const u8, c: u8) bool {
    const Class = enum { alnum, alpha, blank, cntrl, digit, graph, lower, print, punct, space, upper, xdigit };
    const class = std.meta.stringToEnum(Class, name) orelse return false;
    return switch (class) {
        .alnum => std.ascii.isAlphanumeric(c),
        .alpha => std.ascii.isAlphabetic(c),
        .blank => c == ' ' or c == '\t',
        .cntrl => std.ascii.isControl(c),
        .digit => std.ascii.isDigit(c),
        .graph => std.ascii.isPrint(c) and c != ' ',
        .lower => std.ascii.isLower(c),
        .print => std.ascii.isPrint(c),
        .punct => std.ascii.isPrint(c) and c != ' ' and !std.ascii.isAlphanumeric(c),
        .space => std.ascii.isWhitespace(c),
        .upper => std.ascii.isUpper(c),
        .xdigit => std.ascii.isHex(c),
    };
}

test "segment wildcards" {
    const expect = std.testing.expect;
    try expect(matchSegment("*.zig", "main.zig"));
    try expect(!matchSegment("*.zig", "main.zig.bak"));
    try expect(matchSegment("a?c", "abc"));
    try expect(matchSegment("[a-c]x", "bx"));
    try expect(!matchSegment("[!a-c]x", "bx"));
    try expect(matchSegment("\\*", "*"));
    try expect(matchSegment("*a*b*", "xxayybzz"));
}

test "posix classes" {
    const expect = std.testing.expect;
    try expect(matchSegment("[[:alpha:]]x", "bx"));
    try expect(!matchSegment("[[:alpha:]]x", "1x"));
    try expect(matchSegment("[[:digit:]_]", "_"));
    try expect(matchSegment("[![:digit:]]", "a"));
    try expect(!matchSegment("[![:digit:]]", "7"));
    try expect(matchSegment("[[:upper:][:digit:]]", "Q"));
    try expect(!matchSegment("[[:nope:]]", "a"));
}

test "byte order mark does not hide the first rule" {
    const gpa = std.testing.allocator;
    var set: RuleSet = .{};
    defer set.rules.deinit(gpa);
    try set.addFile(gpa, "", "\xEF\xBB\xBFprivate.txt\n");
    try std.testing.expect(set.isIgnored("private.txt", false));
}

test "double star" {
    const expect = std.testing.expect;
    try expect(matchPath("a/**/b", "a/b"));
    try expect(matchPath("a/**/b", "a/x/y/b"));
    try expect(matchPath("a/**", "a/x"));
    try expect(!matchPath("a/**", "a"));
    try expect(matchPath("**/x/y", "p/q/x/y"));
    try expect(!matchPath("a/*", "a/x/y"));
}

test "rule precedence, anchoring and directory rules" {
    const gpa = std.testing.allocator;
    var set: RuleSet = .{};
    defer set.rules.deinit(gpa);
    try set.addFile(gpa, "", "*.log\n!keep.log\n/root.txt\nbuild/\n# comment\n");
    try set.addFile(gpa, "sub/", "keep.log\n");

    const expect = std.testing.expect;
    try expect(set.isIgnored("a/b.log", false));
    try expect(!set.isIgnored("keep.log", false));
    try expect(set.isIgnored("sub/keep.log", false));
    try expect(set.isIgnored("root.txt", false));
    try expect(!set.isIgnored("a/root.txt", false));
    try expect(set.isIgnored("a/build", true));
    try expect(!set.isIgnored("a/build", false));
}
