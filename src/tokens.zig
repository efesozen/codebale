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

/// Weights in thousandths of a token. They are fitted to o200k_base,
/// cl100k_base and Qwen2.5 counts on open-source code in 16 languages, then
/// raised by 10% so the estimate errs on the high side; see
/// scripts/calibrate-tokens.py.
const Weights = struct {
    letter_run: usize = 1081,
    letter_char: usize = 14,
    digit_run: usize = 569,
    digit_char: usize = 1104,
    punct_run: usize = 476,
    punct_char: usize = 195,
    /// Per byte of non-ASCII text. Raised by hand from the fitted 470: the
    /// corpus is almost all ASCII, and Turkish prose came out too low.
    high_char: usize = 700,
    /// Only runs of two or more; a single space merges into the next token.
    space_run: usize = 1015,
    space_char: usize = 10,
    newline_run: usize = 802,
};
const weights: Weights = .{};

pub fn estimate(text: []const u8) usize {
    var units: usize = 0;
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
            else => while (i < text.len and classes[text[i]] == class) : (i += 1) {},
        }
        const len = i - start;
        units += switch (class) {
            .letter => weights.letter_run + len * weights.letter_char,
            .digit => weights.digit_run + len * weights.digit_char,
            .punct => weights.punct_run + len * weights.punct_char,
            .high => len * weights.high_char,
            .space => if (len > 1) weights.space_run + len * weights.space_char else 0,
            .newline => weights.newline_run,
        };
    }
    return (units + 999) / 1000;
}

test "estimate basics" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(0, estimate(""));
    // Two words; the single space between them is free.
    try expectEqual(3, estimate("hello world"));
    // camelCase splits into two words.
    try expectEqual(3, estimate("fooBar"));
    // Digits count about one token each, as Qwen and Llama split them.
    try expectEqual(7, estimate("12345"));
    // A run of mixed punctuation is one cluster.
    try expectEqual(2, estimate("();"));
    // Long whitespace grows slowly with its length.
    try expectEqual(2, estimate("        "));
}
