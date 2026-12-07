//! Replaces well-known secret formats in file contents with a placeholder.
//!
//! Only formats with a distinctive prefix are matched, so ordinary code is not
//! touched. This is a safety net for common keys, not a full secret scanner.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Redaction = struct {
    /// 1-based line of the start of the secret.
    line: usize,
    kind: []const u8,
};

pub const Result = struct {
    content: []const u8,
    redactions: []const Redaction,
};

const Charset = enum {
    /// A-Z 0-9
    upper_alnum,
    /// A-Z a-z 0-9
    alnum,
    /// A-Z a-z 0-9 _
    word,
    /// A-Z a-z 0-9 _ -
    token,
    /// A-Z a-z 0-9 -
    alnum_dash,

    fn has(charset: Charset, c: u8) bool {
        return switch (charset) {
            .upper_alnum => std.ascii.isUpper(c) or std.ascii.isDigit(c),
            .alnum => std.ascii.isAlphanumeric(c),
            .word => std.ascii.isAlphanumeric(c) or c == '_',
            .token => std.ascii.isAlphanumeric(c) or c == '_' or c == '-',
            .alnum_dash => std.ascii.isAlphanumeric(c) or c == '-',
        };
    }
};

const Rule = struct {
    kind: []const u8,
    prefix: []const u8,
    charset: Charset,
    /// Characters required after the prefix.
    min: usize,
    /// When set, the run after the prefix must be exactly `min` characters long.
    exact: bool = false,
};

/// Longer prefixes come before shorter ones that share a start.
const rules = [_]Rule{
    .{ .kind = "aws-access-key", .prefix = "AKIA", .charset = .upper_alnum, .min = 16, .exact = true },
    .{ .kind = "aws-access-key", .prefix = "ASIA", .charset = .upper_alnum, .min = 16, .exact = true },
    .{ .kind = "google-api-key", .prefix = "AIza", .charset = .token, .min = 35, .exact = true },
    .{ .kind = "github-token", .prefix = "github_pat_", .charset = .word, .min = 22 },
    .{ .kind = "github-token", .prefix = "ghp_", .charset = .alnum, .min = 36 },
    .{ .kind = "github-token", .prefix = "gho_", .charset = .alnum, .min = 36 },
    .{ .kind = "github-token", .prefix = "ghu_", .charset = .alnum, .min = 36 },
    .{ .kind = "github-token", .prefix = "ghs_", .charset = .alnum, .min = 36 },
    .{ .kind = "github-token", .prefix = "ghr_", .charset = .alnum, .min = 36 },
    .{ .kind = "gitlab-token", .prefix = "glpat-", .charset = .token, .min = 20 },
    .{ .kind = "slack-token", .prefix = "xoxb-", .charset = .alnum_dash, .min = 10 },
    .{ .kind = "slack-token", .prefix = "xoxp-", .charset = .alnum_dash, .min = 10 },
    .{ .kind = "slack-token", .prefix = "xoxa-", .charset = .alnum_dash, .min = 10 },
    .{ .kind = "slack-token", .prefix = "xoxr-", .charset = .alnum_dash, .min = 10 },
    .{ .kind = "slack-token", .prefix = "xoxs-", .charset = .alnum_dash, .min = 10 },
    .{ .kind = "stripe-secret-key", .prefix = "sk_live_", .charset = .alnum, .min = 16 },
    .{ .kind = "stripe-secret-key", .prefix = "rk_live_", .charset = .alnum, .min = 16 },
    .{ .kind = "anthropic-api-key", .prefix = "sk-ant-", .charset = .token, .min = 20 },
    .{ .kind = "openai-api-key", .prefix = "sk-proj-", .charset = .token, .min = 20 },
    .{ .kind = "openai-api-key", .prefix = "sk-svcacct-", .charset = .token, .min = 20 },
    .{ .kind = "openai-api-key", .prefix = "sk-admin-", .charset = .token, .min = 20 },
};

const private_key_kind = "private-key";
const begin_marker = "-----BEGIN ";
const end_marker = "-----END ";
const key_words = "PRIVATE KEY";
const key_suffix = key_words ++ "-----";

/// The first two bytes of every prefix. Most positions fail this one lookup,
/// which keeps the scan close to memory speed even on common letters.
const Pairs = std.bit_set.StaticBitSet(1 << 16);
const starts: Pairs = blk: {
    var set: Pairs = .empty;
    for (rules) |rule| set.set(pairKey(rule.prefix));
    set.set(pairKey(begin_marker));
    break :blk set;
};

fn pairKey(bytes: []const u8) usize {
    return @as(usize, bytes[0]) << 8 | bytes[1];
}

const Match = struct { start: usize, end: usize, kind: []const u8 };

/// Returns null when nothing was found; the content is then left as it is.
pub fn redact(arena: Allocator, content: []const u8) Allocator.Error!?Result {
    var matches: std.ArrayList(Match) = .empty;
    defer matches.deinit(arena);

    var i: usize = 0;
    while (i + 1 < content.len) {
        if (!starts.isSet(pairKey(content[i..]))) {
            i += 1;
            continue;
        }
        if (matchAt(content, i)) |m| {
            try matches.append(arena, m);
            i = m.end;
        } else i += 1;
    }
    if (matches.items.len == 0) return null;

    var out: std.ArrayList(u8) = .empty;
    const redactions = try arena.alloc(Redaction, matches.items.len);
    var line: usize = 1;
    var pos: usize = 0;
    for (matches.items, redactions) |m, *r| {
        line += std.mem.countScalar(u8, content[pos..m.start], '\n');
        r.* = .{ .line = line, .kind = m.kind };
        try out.appendSlice(arena, content[pos..m.start]);
        try out.print(arena, "[REDACTED {s}]", .{m.kind});
        line += std.mem.countScalar(u8, content[m.start..m.end], '\n');
        pos = m.end;
    }
    try out.appendSlice(arena, content[pos..]);
    return .{ .content = try out.toOwnedSlice(arena), .redactions = redactions };
}

fn matchAt(content: []const u8, i: usize) ?Match {
    const rest = content[i..];
    if (std.mem.startsWith(u8, rest, begin_marker)) return matchPrivateKey(content, i);

    // A prefix glued to a longer word, such as "MYAKIA...", is not a key.
    if (i > 0 and Charset.token.has(content[i - 1])) return null;
    for (rules) |rule| {
        if (!std.mem.startsWith(u8, rest, rule.prefix)) continue;
        var end = i + rule.prefix.len;
        while (end < content.len and rule.charset.has(content[end])) end += 1;
        const run = end - i - rule.prefix.len;
        if (run < rule.min) continue;
        if (rule.exact) {
            if (run != rule.min) continue;
            // The key must not run on into more word characters.
            if (end < content.len and Charset.token.has(content[end])) continue;
        }
        return .{ .start = i, .end = end, .kind = rule.kind };
    }
    return null;
}

/// A PEM private key: the BEGIN header, a base64 body on the next line, and
/// everything through the END footer. The line break after the header may be
/// real or written as "\n" inside a string, as in JSON credential files.
/// Without an END footer, everything to the end of the file is redacted.
fn matchPrivateKey(content: []const u8, i: usize) ?Match {
    // The label is empty or upper-case words, such as "RSA " or "ENCRYPTED ".
    var pos = i + begin_marker.len;
    const label_start = pos;
    while (pos < content.len and (std.ascii.isUpper(content[pos]) or content[pos] == ' ')) pos += 1;
    const words = content[label_start..pos];
    if (words.len > 24 + key_words.len or !std.mem.endsWith(u8, words, key_words)) return null;
    if (!std.mem.startsWith(u8, content[pos..], "-----")) return null;
    pos += "-----".len;

    const breaks = [_][]const u8{ "\r\n", "\n", "\\r\\n", "\\n" };
    for (breaks) |line_break| {
        if (std.mem.startsWith(u8, content[pos..], line_break)) {
            pos += line_break.len;
            break;
        }
    } else return null;
    if (pos >= content.len or !isBase64(content[pos])) return null;

    while (std.mem.indexOfPos(u8, content, pos, end_marker)) |at| {
        const footer = content[at..@min(content.len, at + end_marker.len + 24 + key_suffix.len)];
        if (std.mem.indexOf(u8, footer, key_suffix)) |s| {
            return .{ .start = i, .end = at + s + key_suffix.len, .kind = private_key_kind };
        }
        pos = at + end_marker.len;
    }
    return .{ .start = i, .end = content.len, .kind = private_key_kind };
}

fn isBase64(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '+' or c == '/';
}

// Test keys are assembled from pieces so this file does not itself look like it
// holds secrets to scanners such as gitleaks.
const aws_key = "AKIA" ++ "Z7Q4N2XW5RT8YB3K";
const github_token = "ghp_" ++ "a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8";

fn expectRedacted(input: []const u8, want: []const u8, kinds: []const []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const result = (try redact(arena_state.allocator(), input)) orelse return error.NothingRedacted;
    try std.testing.expectEqualStrings(want, result.content);
    try std.testing.expectEqual(kinds.len, result.redactions.len);
    for (kinds, result.redactions) |kind, r| try std.testing.expectEqualStrings(kind, r.kind);
}

fn expectUntouched(input: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expect(try redact(arena_state.allocator(), input) == null);
}

test "redacts known key formats" {
    try expectRedacted(
        "id = \"" ++ aws_key ++ "\"\ntoken: " ++ github_token ++ "\n",
        "id = \"[REDACTED aws-access-key]\"\ntoken: [REDACTED github-token]\n",
        &.{ "aws-access-key", "github-token" },
    );
    try expectRedacted("k=" ++ "sk-ant-" ++ "api03-abcdefghijklmnopqrstuvwxyz_0123", "k=[REDACTED anthropic-api-key]", &.{"anthropic-api-key"});
    try expectRedacted("k=" ++ "sk-proj-" ++ "abcdefghijklmnopqrstuvwxyz", "k=[REDACTED openai-api-key]", &.{"openai-api-key"});
    try expectRedacted("AIza" ++ "SyA1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q", "[REDACTED google-api-key]", &.{"google-api-key"});
    try expectRedacted("xoxb-" ++ "1234567890-abcdefghij", "[REDACTED slack-token]", &.{"slack-token"});
    try expectRedacted("sk_live_" ++ "abcdefghijklmnop1234", "[REDACTED stripe-secret-key]", &.{"stripe-secret-key"});
    try expectRedacted("glpat-" ++ "abcdefghij0123456789", "[REDACTED gitlab-token]", &.{"gitlab-token"});
}

test "redacts private key blocks" {
    const block = "-----BEGIN " ++ "RSA PRIVATE KEY-----\nMIIabc\ndef\n-----END " ++ "RSA PRIVATE KEY-----";
    try expectRedacted("a\n" ++ block ++ "\nb\n", "a\n[REDACTED private-key]\nb\n", &.{"private-key"});
    // Without an END line the rest of the file goes.
    try expectRedacted("a\n-----BEGIN " ++ "PRIVATE KEY-----\nMIIabc\n", "a\n[REDACTED private-key]", &.{"private-key"});
    // Public keys and certificates stay.
    try expectUntouched("-----BEGIN PUBLIC KEY-----\nMIIabc\n-----END PUBLIC KEY-----\n");
    try expectUntouched("-----BEGIN CERTIFICATE-----\nMIIabc\n");
    // A JSON credential file keeps the key in one string with escaped newlines.
    try expectRedacted(
        "{\"private_key\": \"-----BEGIN " ++ "PRIVATE KEY-----\\nMIIEv\\n-----END " ++ "PRIVATE KEY-----\\n\", \"id\": 1}",
        "{\"private_key\": \"[REDACTED private-key]\\n\", \"id\": 1}",
        &.{"private-key"},
    );
    // Code and docs that only name the header are not keys.
    try expectUntouched("if line == \"-----BEGIN " ++ "RSA PRIVATE KEY-----\":\n    in_key = True\n");
    try expectUntouched("/// \"-----BEGIN ... PRIVATE KEY-----\" through the END line.\n");
    try expectUntouched("-----BEGIN " ++ "PRIVATE KEY-----\n\n");
}

test "leaves ordinary code alone" {
    try expectUntouched("const AKIA = 1; // AKIA prefix alone\n");
    try expectUntouched("MY" ++ aws_key ++ "\n");
    try expectUntouched(aws_key ++ "MORE\n");
    try expectUntouched("ghp_short\nsk-ant-\nsk_live_x\nxoxb-1\n");
    try expectUntouched("if (a-----b) {}\n-----BEGIN\n");
}

test "reports the line of each secret" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const input = "a\n-----BEGIN " ++ "EC PRIVATE KEY-----\nx\n-----END " ++ "EC PRIVATE KEY-----\n\n" ++ github_token ++ "\n";
    const result = (try redact(arena_state.allocator(), input)).?;
    try std.testing.expectEqual(2, result.redactions[0].line);
    try std.testing.expectEqual(6, result.redactions[1].line);
}
