//! Latin-script word spans, Unicode equality keys, and exact grapheme casing.

/// A replaceable word in the original bytes, with an owned lowercase NFC key.
pub const Token = struct {
    start: usize,
    end: usize,
    width: usize,
    key: []const u8,
};

/// Finds Latin-letter words without copying or changing the bytes between them.
/// Interior apostrophes occupy one replacement position. Invalid UTF-8 is left alone.
pub fn tokenize(allocator: Allocator, input: []const u8) Allocator.Error![]Token {
    var tokens: ArrayList(Token) = .empty;
    errdefer {
        for (tokens.items) |token| allocator.free(token.key);
        tokens.deinit(allocator);
    }

    var iterator: ClusterIterator = .{ .input = input };
    var start: usize = 0;
    var end: usize = 0;
    var width: usize = 0;
    while (iterator.next()) |cluster| {
        const kind = clusterKind(input[cluster.start..cluster.end]);
        const joins = kind == .apostrophe and width > 0 and nextIsLatin(iterator);
        if (kind == .latin or joins) {
            if (width == 0) start = cluster.start;
            end = cluster.end;
            width += 1;
        } else if (width > 0) {
            try appendToken(allocator, &tokens, input, start, end, width);
            width = 0;
        }
    }
    if (width > 0) try appendToken(allocator, &tokens, input, start, end, width);
    return tokens.toOwnedSlice(allocator);
}

/// Releases the tokens and their equality keys.
pub fn deinitTokens(allocator: Allocator, tokens: []Token) void {
    for (tokens) |token| allocator.free(token.key);
    allocator.free(tokens);
}

/// Mirrors each source grapheme's case onto a lowercase ASCII Latin replacement.
/// The replacement length must equal the source word's grapheme count.
/// Uncased positions, including interior apostrophes, become lowercase letters.
/// Non-Latin marks and format characters inside a cluster remain byte-for-byte intact.
pub fn renderReplacement(source_word: []const u8, replacement: []const u8, output: *Writer) Writer.Error!void {
    var iterator: ClusterIterator = .{ .input = source_word };
    var index: usize = 0;
    while (iterator.next()) |cluster| : (index += 1) {
        assert(index < replacement.len);
        assert(std.ascii.isAlphabetic(replacement[index]));
        var cursor = cluster.start;
        while (cursor < cluster.end) {
            const cp = decode(source_word[cursor..cluster.end]).?;
            if (isLatin(cp.value) or isApostrophe(cp.value)) {
                const letter = if (LetterCasing.isUpper(cp.value) or LetterCasing.isTitlecase(cp.value))
                    std.ascii.toUpper(replacement[index])
                else
                    std.ascii.toLower(replacement[index]);
                try output.writeByte(letter);
            } else if (!isLatinMark(cp.value)) {
                try output.writeAll(source_word[cursor..][0..cp.len]);
            }
            cursor += cp.len;
        }
    }
    assert(index == replacement.len);
}

const Kind = enum { latin, apostrophe, other };

// Unicode 16.0.0 ScriptExtensions.txt, Scripts.txt, and DerivedGeneralCategory.txt:
// common/inherited marks with explicit script extensions that exclude Latin.
const NON_LATIN_MARK_RANGES = [_][2]u21{
    .{ 0x0342, 0x0342 },
    .{ 0x0345, 0x0345 },
    .{ 0x064b, 0x0655 },
    .{ 0x0670, 0x0670 },
    .{ 0x1cd0, 0x1cd2 },
    .{ 0x1cd4, 0x1ce8 },
    .{ 0x1ced, 0x1ced },
    .{ 0x1cf4, 0x1cf4 },
    .{ 0x1cf7, 0x1cf9 },
    .{ 0x1dc0, 0x1dc1 },
    .{ 0x1dfa, 0x1dfa },
    .{ 0x302a, 0x302d },
    .{ 0x3099, 0x309a },
    .{ 0x102e0, 0x102e0 },
    .{ 0x1133b, 0x1133b },
};

const Codepoint = struct {
    value: u21,
    len: usize,
};

const Cluster = struct {
    start: usize,
    end: usize,
};

const ClusterIterator = struct {
    input: []const u8,
    index: usize = 0,

    fn next(iterator: *ClusterIterator) ?Cluster {
        if (iterator.index == iterator.input.len) return null;
        const start = iterator.index;
        var previous = decode(iterator.input[start..]) orelse {
            iterator.index += 1;
            return .{ .start = start, .end = iterator.index };
        };
        iterator.index += previous.len;
        var state: Graphemes.IterState = .{};
        while (iterator.index < iterator.input.len) {
            const next_cp = decode(iterator.input[iterator.index..]) orelse break;
            if (previous.value < 0x80 and next_cp.value < 0x80 and previous.value != '\r') break;
            if (Graphemes.graphemeBreak(previous.value, next_cp.value, &state)) break;
            iterator.index += next_cp.len;
            previous = next_cp;
        }
        return .{ .start = start, .end = iterator.index };
    }
};

fn decode(input: []const u8) ?Codepoint {
    if (input.len == 0) return null;
    if (input[0] < 0x80) return .{ .value = input[0], .len = 1 };
    const len = utf8ByteSequenceLength(input[0]) catch return null;
    if (len > input.len) return null;
    return .{ .value = utf8Decode(input[0..len]) catch return null, .len = len };
}

fn clusterKind(bytes: []const u8) Kind {
    var index: usize = 0;
    while (index < bytes.len) {
        const cp = decode(bytes[index..]) orelse return .other;
        if (isLatin(cp.value)) return .latin;
        if (isApostrophe(cp.value)) return .apostrophe;
        index += cp.len;
    }
    return .other;
}

fn isLatin(cp: u21) bool {
    if (cp < 0x80) return std.ascii.isAlphabetic(@intCast(cp));
    return Scripts.script(cp) == .Latin and GeneralCategories.isLetter(cp);
}

fn isApostrophe(cp: u21) bool {
    return switch (cp) {
        '\'', 0x2018, 0x2019, 0x02bc, 0xff07 => true,
        else => false,
    };
}

fn isLatinMark(cp: u21) bool {
    if (!GeneralCategories.isMark(cp)) return false;
    const script = Scripts.script(cp);
    if (script == .Latin) return true;
    if (script != .Inherited and script != .Common) return false;
    var low: usize = 0;
    var high = NON_LATIN_MARK_RANGES.len;
    while (low < high) {
        const mid = low + (high - low) / 2;
        const range = NON_LATIN_MARK_RANGES[mid];
        if (cp < range[0]) {
            high = mid;
        } else if (cp > range[1]) {
            low = mid + 1;
        } else return false;
    }
    return true;
}

fn nextIsLatin(iterator: ClusterIterator) bool {
    var lookahead = iterator;
    const next = lookahead.next() orelse return false;
    return clusterKind(iterator.input[next.start..next.end]) == .latin;
}

fn appendToken(allocator: Allocator, tokens: *ArrayList(Token), input: []const u8, start: usize, end: usize, width: usize) Allocator.Error!void {
    const key = try lowerKey(allocator, input[start..end]);
    errdefer allocator.free(key);
    try tokens.append(allocator, .{ .start = start, .end = end, .width = width, .key = key });
}

fn lowerKey(allocator: Allocator, input: []const u8) Allocator.Error![]const u8 {
    var lowered: ArrayList(u8) = .empty;
    defer lowered.deinit(allocator);
    try lowered.ensureTotalCapacity(allocator, input.len);
    var index: usize = 0;
    while (index < input.len) {
        const cp = decode(input[index..]).?;
        index += cp.len;
        if (isApostrophe(cp.value)) {
            try lowered.append(allocator, '\'');
        } else if (cp.value < 0x80) {
            try lowered.append(allocator, std.ascii.toLower(@intCast(cp.value)));
        } else if (LetterCasing.lowerMapped(cp.value)) |mapping| {
            for (mapping) |mapped| try appendCodepoint(allocator, &lowered, mapped);
        } else {
            try appendCodepoint(allocator, &lowered, cp.value);
        }
    }
    const normalized = try Normalize.nfc(allocator, lowered.items);
    if (normalized.allocated) return normalized.slice;
    return lowered.toOwnedSlice(allocator);
}

fn appendCodepoint(allocator: Allocator, bytes: *ArrayList(u8), cp: u21) Allocator.Error!void {
    var encoded: [4]u8 = undefined;
    const len = utf8Encode(cp, &encoded) catch unreachable;
    try bytes.appendSlice(allocator, encoded[0..len]);
}

//| Tests

const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const expectEqualStrings = testing.expectEqualStrings;

test "Latin words retain their source spans and grapheme widths" {
    const input = "  Café\te\u{301}lan, Æsir; ﬃ ſ Œ ẞ ＡＢ ɐ Ꭓ.\n";
    const expected = [_][]const u8{ "Café", "e\u{301}lan", "Æsir", "ﬃ", "ſ", "Œ", "ẞ", "ＡＢ", "ɐ", "Ꭓ" };
    const widths = [_]usize{ 4, 4, 4, 1, 1, 1, 1, 2, 1, 1 };
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(expected.len, tokens.len);
    for (tokens, expected, widths) |token, word, width| {
        try expectEqualStrings(word, input[token.start..token.end]);
        try expectEqual(width, token.width);
        try expectEqual(width, graphemeCount(word));
    }
}

test "apostrophes join only between Latin letters and normalize in keys" {
    const input = "'he'll' he’ll HE‘LL rockʼnʼroll l＇été a''b ‘x’";
    const words = [_][]const u8{ "he'll", "he’ll", "HE‘LL", "rockʼnʼroll", "l＇été", "a", "b", "x" };
    const widths = [_]usize{ 5, 5, 5, 11, 5, 1, 1, 1 };
    const keys = [_][]const u8{ "he'll", "he'll", "he'll", "rock'n'roll", "l'été", "a", "b", "x" };
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(words.len, tokens.len);
    for (tokens, words, widths, keys) |token, word, width, key| {
        try expectEqualStrings(word, input[token.start..token.end]);
        try expectEqual(width, token.width);
        try expectEqualStrings(key, token.key);
    }
}

test "Unicode lowercase keys equate case and canonical accents without expanding ligatures" {
    const input = "CAFÉ Cafe\u{301} İ i\u{307} Ǆ ǅ ǆ ẞ ß ﬃ";
    const expected = [_][]const u8{ "café", "café", "i\u{307}", "i\u{307}", "ǆ", "ǆ", "ǆ", "ß", "ß", "ﬃ" };
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(expected.len, tokens.len);
    for (tokens, expected) |token, key| try expectEqualStrings(key, token.key);
}

test "case mirrors each grapheme including titlecase and uncased apostrophes" {
    const Case = struct { source: []const u8, replacement: []const u8, expected: []const u8 };
    const cases = [_]Case{
        .{ .source = "SpOnGeBoB", .replacement = "ciceronis", .expected = "CiCeRoNiS" },
        .{ .source = "HELLO", .replacement = "salve", .expected = "SALVE" },
        .{ .source = "Cafe\u{301}", .replacement = "rosa", .expected = "Rosa" },
        .{ .source = "Æſǅẞﬃ", .replacement = "amore", .expected = "AmORe" },
        .{ .source = "HE’LL", .replacement = "salve", .expected = "SAlVE" },
        .{ .source = "he’ll", .replacement = "salve", .expected = "salve" },
    };
    var buffer: [32]u8 = undefined;
    for (cases) |case| {
        var output: Writer = .fixed(&buffer);
        try renderReplacement(case.source, case.replacement, &output);
        try expectEqualStrings(case.expected, output.buffered());
        try expectEqual(graphemeCount(case.source), graphemeCount(output.buffered()));
    }
}

test "non-Latin scripts punctuation emoji numbers and isolated marks remain gaps" {
    const input = "🙂\u{301} 42 ×÷—中文 Ελληνικά Кириллица हिन्दी 𝔸 Ⅷ\r\nhello世界Жaβ!";
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(2, tokens.len);
    try expectEqualStrings("hello", input[tokens[0].start..tokens[0].end]);
    try expectEqualStrings("a", input[tokens[1].start..tokens[1].end]);
    try expectEqualStrings("世界Ж", input[tokens[0].end..tokens[1].start]);
    try expectEqualStrings("β!", input[tokens[1].end..]);
}

test "Latin letters inside unusual clusters change while non-letter contents remain intact" {
    const input = "a\u{200d} a\u{05b0} \u{0600}A B";
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(4, tokens.len);
    const expected = [_][]const u8{ "e\u{200d}", "e\u{05b0}", "\u{0600}E", "E" };
    var buffer: [32]u8 = undefined;
    for (tokens, expected) |token, rendered| {
        try expectEqual(1, token.width);
        var output: Writer = .fixed(&buffer);
        try renderReplacement(input[token.start..token.end], "e", &output);
        try expectEqualStrings(rendered, output.buffered());
        try expectEqual(1, graphemeCount(output.buffered()));
    }
}

test "script-specific inherited marks survive replacement beside ordinary Latin accents" {
    const input = "a\u{0301}\u{064e}B\u{0342}\u{0345}c\u{3099}\u{302a}d\u{1cd0}";
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(1, tokens.len);
    try expectEqual(4, tokens[0].width);
    var buffer: [64]u8 = undefined;
    var output: Writer = .fixed(&buffer);
    try renderReplacement(input, "rosa", &output);
    try expectEqualStrings("r\u{064e}O\u{0342}\u{0345}s\u{3099}\u{302a}a\u{1cd0}", output.buffered());
    try expectEqual(graphemeCount(input), graphemeCount(output.buffered()));
}

test "malformed UTF-8 never enters a replaceable word" {
    const input = "ab\xffCd \xc0\xafef \xed\xa0\x80g \xf4\x90\x80\x80hi \xe2\x82";
    const expected = [_][]const u8{ "ab", "Cd", "ef", "g", "hi" };
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(expected.len, tokens.len);
    for (tokens, expected) |token, word| try expectEqualStrings(word, input[token.start..token.end]);
}

test "long combining clusters have no byte-sized length limit" {
    const marks: [200][2]u8 = @splat("\u{0301}".*);
    const input = "A" ++ std.mem.asBytes(&marks).* ++ "b";
    const tokens = try tokenize(testing.allocator, input);
    defer deinitTokens(testing.allocator, tokens);
    try expectEqual(1, tokens.len);
    try expectEqual(2, tokens[0].width);
    try expectEqual(input.len, tokens[0].end);
    var buffer: [2]u8 = undefined;
    var output: Writer = .fixed(&buffer);
    try renderReplacement(input, "ab", &output);
    try expectEqualStrings("Ab", output.buffered());
}

test "empty and punctuation-only inputs allocate no word keys" {
    for ([_][]const u8{ "", "\r\n \t!!!🙂中文\xff'’\u{301}" }) |input| {
        const tokens = try tokenize(testing.allocator, input);
        defer deinitTokens(testing.allocator, tokens);
        try expectEqual(0, tokens.len);
    }
}

test "randomized Latin substitutions preserve grapheme boundaries and unrelated codepoints" {
    const bases = [_]u21{ 'a', 'A', 'é', 'É', 'ǅ', 'ß', 'ẞ', 'ﬃ', 'Ａ', 'ɐ', 0x1df00 };
    const accents = [_]u21{ 0x0301, 0x0308, 0x034f, 0x0363, 0x1ab0, 0xfe0f, 0xe0100 };
    const retained = [_]u21{
        ' ',     '\t',    '\r',    '\n',   '.',     '-',     0x200d,  0x200c,
        0x200e,  0x2060,  0x0600,  0x06dd, 0x070f,  0x110bd, 0x11a3a, 0x05b0,
        0x064e,  0x0903,  0x093e,  0x094d, 0x1f3fb, 0x1f469, 0x1f680, 0x1f1e6,
        0x1f1e7, 0x1100,  0x1161,  0x11a8, 0x4e2d,  0x03b2,  0x0416,  0x0915,
        0x0342,  0x0345,  0x0670,  0x1cd0, 0x1cf7,  0x1dc0,  0x1dfa,  0x302a,
        0x3099,  0x102e0, 0x1133b,
    };
    const apostrophes = [_]u21{ '\'', 0x2018, 0x2019, 0x02bc, 0xff07 };
    var generator: std.Random.DefaultPrng = .init(0x51ce_2026);
    const random = generator.random();
    var input: ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var output_buffer: [2048]u8 = undefined;
    var replacement: [256]u8 = @splat('q');
    var original_retained: [2048]u8 = undefined;
    var rendered_retained: [2048]u8 = undefined;

    for (0..512) |trial| {
        input.clearRetainingCapacity();
        for (0..24) |_| {
            if (random.boolean()) try appendCodepoint(testing.allocator, &input, retained[random.uintLessThan(usize, retained.len)]);
            try appendCodepoint(testing.allocator, &input, bases[random.uintLessThan(usize, bases.len)]);
            for (0..random.uintLessThan(usize, 5)) |_| {
                const pool: []const u21 = if (random.boolean()) &accents else &retained;
                try appendCodepoint(testing.allocator, &input, pool[random.uintLessThan(usize, pool.len)]);
            }
            if (random.boolean()) try appendCodepoint(testing.allocator, &input, apostrophes[random.uintLessThan(usize, apostrophes.len)]);
        }
        errdefer std.debug.print("Unicode substitution trial {d}: {any}\n", .{ trial, input.items });
        const tokens = try tokenize(testing.allocator, input.items);
        defer deinitTokens(testing.allocator, tokens);
        var output: Writer = .fixed(&output_buffer);
        var cursor: usize = 0;
        for (tokens) |token| {
            try output.writeAll(input.items[cursor..token.start]);
            const start = output.end;
            try renderReplacement(input.items[token.start..token.end], replacement[0..token.width], &output);
            try expectEqual(graphemeCount(input.items[token.start..token.end]), token.width);
            try expectEqual(token.width, graphemeCount(output.buffered()[start..]));
            cursor = token.end;
        }
        try output.writeAll(input.items[cursor..]);
        try expectEqual(graphemeCount(input.items), graphemeCount(output.buffered()));
        try expectEqualStrings(
            try retainedCodepoints(input.items, &retained, &original_retained),
            try retainedCodepoints(output.buffered(), &retained, &rendered_retained),
        );
    }
}

fn retainedCodepoints(input: []const u8, retained: []const u21, buffer: []u8) Writer.Error![]const u8 {
    var output: Writer = .fixed(buffer);
    var index: usize = 0;
    while (index < input.len) {
        const cp = decode(input[index..]).?;
        if (std.mem.indexOfScalar(u21, retained, cp.value) != null) try output.writeAll(input[index..][0..cp.len]);
        index += cp.len;
    }
    return output.buffered();
}

fn graphemeCount(input: []const u8) usize {
    var iterator = Graphemes.iterator(input);
    var count: usize = 0;
    while (iterator.next()) |_| count += 1;
    return count;
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const utf8ByteSequenceLength = std.unicode.utf8ByteSequenceLength;
const utf8Decode = std.unicode.utf8Decode;
const utf8Encode = std.unicode.utf8Encode;
const Graphemes = @import("Graphemes");
const GeneralCategories = @import("GeneralCategories");
const LetterCasing = @import("LetterCasing");
const Normalize = @import("Normalize");
const Scripts = @import("Scripts");
