//! Dependency-free token estimate. It approximates how BPE tokenizers split
//! source code; it is not the tokenizer of any particular model.
const std = @import("std");

const Class = enum { letter, digit, space, newline, punct, high };

const classes: [256]Class = blk: {
    var table: [256]Class = undefined;
    for (&table, 0..) |*slot, i| {
        const c: u8 = @intCast(i);
        slot.* = switch (c) {
            'a'...'z', 'A'...'Z' => .letter,
            '0'...'9' => .digit,
            ' ', '\t', '\r' => .space,
            '\n' => .newline,
            else => if (c >= 0x80) .high else .punct,
        };
    }
    break :blk table;
};

pub fn estimate(text: []const u8) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const class = classes[text[i]];
        const start = i;
        i += 1;
        switch (class) {
            // camelCase boundaries usually start a new token.
            .letter => while (i < text.len and classes[text[i]] == .letter and
                !(std.ascii.isUpper(text[i]) and std.ascii.isLower(text[i - 1]))) : (i += 1)
            {},
            .punct => while (i < text.len and text[i] == text[start]) : (i += 1) {},
            else => while (i < text.len and classes[text[i]] == class) : (i += 1) {},
        }
        const len = i - start;
        total += switch (class) {
            .letter => (len + 5) / 6,
            .digit => (len + 2) / 3,
            // A single space merges into the following token.
            .space => @intFromBool(len > 1),
            .newline => 1,
            .punct => (len + 3) / 4,
            .high => (len + 1) / 2,
        };
    }
    return total;
}

test "estimate basics" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(0, estimate(""));
    try expectEqual(2, estimate("hello world"));
    try expectEqual(2, estimate("fooBar"));
    try expectEqual(2, estimate("12345"));
    try expectEqual(1, estimate("===="));
}
