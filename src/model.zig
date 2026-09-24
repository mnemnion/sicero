//! Read-only stem trigrams and observed word forms from the selected Cicero collection.

/// The beginning-of-sentence stem; word IDs use a separate zero-based namespace.
pub const BOS: u32 = 0;

/// One observed, normalized Latin spelling.
pub const Word = struct {
    text: []const u8,
    stem: u32,
    count: u32,
};

/// Half-open range of word IDs with an exact grapheme length.
pub const CandidateRange = struct {
    start: u32,
    end: u32,
};

/// An immutable view over embedded little-endian data, without allocation or decoding.
pub const Model = struct {
    bytes: []const u8,

    /// Prepared context shared by all candidate expansions of a beam state.
    pub const State = struct {
        model: Model,
        bigram: ?Context,
        trigram: ?Context,
        bigram_range: NgramRange,
        trigram_range: NgramRange,

        /// Score a next stem with searches restricted to this context's records.
        pub fn transition(state: State, next: u32) f64 {
            const model = state.model;
            const unigrams: f64 = @floatFromInt(model.integer(12) - 1);
            const tokens: f64 = @floatFromInt(model.tokenTotal());
            const unigram = (@as(f64, @floatFromInt(model.stemCount(next))) + 0.1) / (tokens + 0.1 * unigrams);
            const bigram = if (state.bigram) |ctx|
                (@as(f64, @floatFromInt(state.bigram_range.count(model, next))) + 8.0 * unigram) / (@as(f64, @floatFromInt(ctx.total)) + 8.0)
            else
                unigram;
            const trigram = if (state.trigram) |ctx|
                (@as(f64, @floatFromInt(state.trigram_range.count(model, next))) + 4.0 * bigram) / (@as(f64, @floatFromInt(ctx.total)) + 4.0)
            else
                bigram;
            return @log(trigram);
        }

        /// Propose attested continuations using the already resolved context.
        pub fn suggest(state: State, len: usize, out: []u32) usize {
            return state.model.suggestContexts(.{ state.trigram, state.bigram }, len, out);
        }
    };

    /// Resolve ngram ranges once before scoring a set of next-word candidates.
    pub fn prepare(model: Model, prev2: u32, prev: u32) State {
        const bigram = model.context(BIGRAM_CONTEXT, prev);
        const trigram = model.context(prev2, prev);
        return .{
            .model = model,
            .bigram = bigram,
            .trigram = trigram,
            .bigram_range = if (bigram) |ctx| model.ngramRange(&.{prev}, ctx, 44, 40) else .{},
            .trigram_range = if (trigram) |ctx| model.ngramRange(&.{ prev2, prev }, ctx, 52, 48) else .{},
        };
    }

    /// Open the embedded corpus in constant time.
    pub fn init() Model {
        return .{ .bytes = @import("corpus").bytes };
    }

    /// Number of attested surface forms.
    pub fn wordCount(model: Model) u32 {
        return model.integer(8);
    }

    /// Longest attested surface form, in graphemes.
    pub fn maxWordLength(model: Model) usize {
        return model.integer(20);
    }

    /// Number of retained Latin tokens in the training corpus.
    pub fn tokenTotal(model: Model) u32 {
        return model.integer(16);
    }

    /// Look up an observed form by word ID.
    pub fn word(model: Model, id: u32) Word {
        std.debug.assert(id < model.wordCount());
        const offset = model.integer(28) + @as(usize, id) * 16;
        const text_offset = model.integer(32) + model.integer(offset);
        const len = std.mem.readInt(u16, model.bytes[offset + 4 ..][0..2], .little);
        return .{
            .text = model.bytes[text_offset..][0..len],
            .stem = model.integer(offset + 8),
            .count = model.integer(offset + 12),
        };
    }

    /// Return all observed spellings with the requested exact width in constant time.
    pub fn candidates(model: Model, len: usize) CandidateRange {
        if (len == 0 or len > model.maxWordLength()) return .{ .start = 0, .end = 0 };
        const offset = model.integer(24) + len * 4;
        return .{ .start = model.integer(offset), .end = model.integer(offset + 4) };
    }

    /// Log probability of the surface form given its stem, using observed frequencies.
    pub fn emission(model: Model, id: u32) f64 {
        const item = model.word(id);
        return @log(@as(f64, @floatFromInt(item.count)) / @as(f64, @floatFromInt(model.stemCount(item.stem))));
    }

    /// Smoothed log probability of the next stem given the preceding two stems.
    pub fn transition(model: Model, prev2: u32, prev: u32, next: u32) f64 {
        const unigrams: f64 = @floatFromInt(model.integer(12) - 1);
        const tokens: f64 = @floatFromInt(model.tokenTotal());
        const unigram = (@as(f64, @floatFromInt(model.stemCount(next))) + 0.1) / (tokens + 0.1 * unigrams);
        const bigram_context = model.context(BIGRAM_CONTEXT, prev);
        const bigram = if (bigram_context) |ctx|
            (@as(f64, @floatFromInt(model.ngramCount(&.{ prev, next }, 44, 40))) + 8.0 * unigram) / (@as(f64, @floatFromInt(ctx.total)) + 8.0)
        else
            unigram;
        const trigram_context = model.context(prev2, prev);
        const trigram = if (trigram_context) |ctx|
            (@as(f64, @floatFromInt(model.ngramCount(&.{ prev2, prev, next }, 52, 48))) + 4.0 * bigram) / (@as(f64, @floatFromInt(ctx.total)) + 4.0)
        else
            bigram;
        return @log(trigram);
    }

    /// Collect likely observed continuations of the exact requested width.
    /// Searches at most 64 successor stems for each trigram and bigram context.
    pub fn suggest(model: Model, prev2: u32, prev: u32, len: usize, out: []u32) usize {
        return model.suggestContexts(.{ model.context(prev2, prev), model.context(BIGRAM_CONTEXT, prev) }, len, out);
    }

    fn suggestContexts(model: Model, contexts: [2]?Context, len: usize, out: []u32) usize {
        if (len == 0 or len > model.maxWordLength()) return 0;
        var used: usize = 0;
        for (contexts) |possible| {
            const ctx = possible orelse continue;
            var i: u32 = 0;
            while (i < ctx.count and used < out.len) : (i += 1) {
                const stem = model.integer(model.integer(64) + @as(usize, ctx.start + i) * 4);
                const id = model.bestVariant(stem, len) orelse continue;
                var exists = false;
                for (out[0..used]) |previous| {
                    if (previous == id) {
                        exists = true;
                        break;
                    }
                }
                if (!exists) {
                    out[used] = id;
                    used += 1;
                }
            }
        }
        return used;
    }

    const Context = struct {
        start: u32,
        count: u32,
        total: u32,
    };

    const NgramRange = struct {
        base: usize = 0,
        stride: usize = 0,
        start: usize = 0,
        end: usize = 0,

        fn count(range: NgramRange, model: Model, next: u32) u32 {
            var low = range.start;
            var high = range.end;
            while (low < high) {
                const middle = low + (high - low) / 2;
                const offset = range.base + middle * range.stride;
                switch (std.math.order(model.integer(offset), next)) {
                    .lt => low = middle + 1,
                    .gt => high = middle,
                    .eq => return model.integer(offset + 4),
                }
            }
            return 0;
        }
    };

    fn ngramRange(model: Model, prefix: []const u32, ctx: Context, offset_field: usize, count_field: usize) NgramRange {
        const stride = (prefix.len + 2) * 4;
        const base = model.integer(offset_field);
        const end = model.integer(count_field);
        var low: usize = 0;
        var high: usize = end;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (model.comparePrefix(base + middle * stride, prefix) == .lt) low = middle + 1 else high = middle;
        }
        const start = low;
        if (ctx.count < 64) {
            high = start + ctx.count;
        } else {
            high = end;
            while (low < high) {
                const middle = low + (high - low) / 2;
                if (model.comparePrefix(base + middle * stride, prefix) != .gt) low = middle + 1 else high = middle;
            }
        }
        return .{ .base = base + prefix.len * 4, .stride = stride, .start = start, .end = high };
    }

    fn comparePrefix(model: Model, offset: usize, prefix: []const u32) std.math.Order {
        for (prefix, 0..) |part, i| {
            const order = std.math.order(model.integer(offset + i * 4), part);
            if (order != .eq) return order;
        }
        return .eq;
    }

    fn integer(model: Model, offset: usize) u32 {
        return std.mem.readInt(u32, model.bytes[offset..][0..4], .little);
    }

    fn stemCount(model: Model, stem: u32) u32 {
        std.debug.assert(stem < model.integer(12));
        return model.integer(model.integer(36) + @as(usize, stem) * 12);
    }

    fn bestVariant(model: Model, stem: u32, len: usize) ?u32 {
        const stem_offset = model.integer(36) + @as(usize, stem) * 12;
        var low: usize = model.integer(stem_offset + 4);
        var high: usize = model.integer(stem_offset + 8);
        const end = high;
        const base = model.integer(68);
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (model.integer(base + middle * 8) < len) {
                low = middle + 1;
            } else {
                high = middle;
            }
        }
        if (low == end or model.integer(base + low * 8) != len) return null;
        return model.integer(base + low * 8 + 4);
    }

    fn context(model: Model, prev2: u32, prev: u32) ?Context {
        var low: usize = 0;
        var high: usize = model.integer(56);
        const end = high;
        const base = model.integer(60);
        while (low < high) {
            const middle = low + (high - low) / 2;
            const offset = base + middle * 20;
            const a = model.integer(offset);
            const b = model.integer(offset + 4);
            if (a < prev2 or (a == prev2 and b < prev)) {
                low = middle + 1;
            } else {
                high = middle;
            }
        }
        if (low == end) return null;
        const offset = base + low * 20;
        if (model.integer(offset) != prev2 or model.integer(offset + 4) != prev) return null;
        return .{
            .start = model.integer(offset + 8),
            .count = model.integer(offset + 12),
            .total = model.integer(offset + 16),
        };
    }

    fn ngramCount(model: Model, key: []const u32, offset_field: usize, count_field: usize) u32 {
        const stride = (key.len + 1) * 4;
        const base = model.integer(offset_field);
        var low: usize = 0;
        var high: usize = model.integer(count_field);
        while (low < high) {
            const middle = low + (high - low) / 2;
            const offset = base + middle * stride;
            var order: std.math.Order = .eq;
            for (key, 0..) |value, part| {
                order = std.math.order(model.integer(offset + part * 4), value);
                if (order != .eq) break;
            }
            switch (order) {
                .lt => low = middle + 1,
                .gt => high = middle,
                .eq => return model.integer(offset + key.len * 4),
            }
        }
        return 0;
    }
};

const BIGRAM_CONTEXT = std.math.maxInt(u32);

//| Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

test "prepared ranges preserve exact scores for observed and unseen continuations" {
    const model = Model.init();
    const count = model.integer(48);
    const base = model.integer(52);
    var i: usize = 0;
    while (i < count) : (i += @max(1, count / 512)) {
        const offset = base + i * 16;
        const prev2 = model.integer(offset);
        const prev = model.integer(offset + 4);
        const next = model.integer(offset + 8);
        const state = model.prepare(prev2, prev);
        try expectEqual(model.transition(prev2, prev, next), state.transition(next));
        const alternative = model.word(@intCast(i % model.wordCount())).stem;
        try expectEqual(model.transition(prev2, prev, alternative), state.transition(alternative));
    }
    const opening = model.prepare(BOS, BOS);
    for (0..model.wordCount()) |id| {
        if (id % 257 != 0) continue;
        const stem = model.word(@intCast(id)).stem;
        try expectEqual(model.transition(BOS, BOS, stem), opening.transition(stem));
    }
}

fn findWord(model: Model, spelling: []const u8) ?u32 {
    const range = model.candidates(spelling.len);
    var low = range.start;
    var high = range.end;
    while (low < high) {
        const middle = low + (high - low) / 2;
        switch (std.mem.order(u8, model.word(middle).text, spelling)) {
            .lt => low = middle + 1,
            .gt => high = middle,
            .eq => return middle,
        }
    }
    return null;
}

test "corpus has full collection scale and all candidate lengths are exact" {
    const model = Model.init();
    try expectEqualStrings("SICERO1\x00", model.bytes[0..8]);
    try expect(model.tokenTotal() > 1_000_000);
    try expect(model.wordCount() > 50_000);
    var total: usize = 0;
    for (1..model.maxWordLength() + 1) |len| {
        const range = model.candidates(len);
        total += range.end - range.start;
        for (range.start..range.end) |id| {
            const item = model.word(@intCast(id));
            try expectEqual(len, item.text.len);
            try expect(item.count > 0);
            for (item.text) |letter| try expect(letter >= 'a' and letter <= 'z');
            if (id > range.start) try expect(std.mem.order(u8, model.word(@intCast(id - 1)).text, item.text) == .lt);
        }
    }
    try expectEqual(model.wordCount(), total);
    try expectEqual(@as(u32, 0), model.candidates(0).end);
    try expectEqual(@as(u32, 0), model.candidates(model.maxWordLength() + 1).end);
}

test "attested opening receives higher probability than unrelated word" {
    const model = Model.init();
    const usque = model.word(findWord(model, "usque").?).stem;
    const tandem = model.word(findWord(model, "tandem").?).stem;
    const abutere = model.word(findWord(model, "abutere").?).stem;
    const elephant = model.word(findWord(model, "elephantos").?).stem;
    try expect(model.transition(usque, tandem, abutere) > model.transition(usque, tandem, elephant));
    try expect(std.math.isFinite(model.transition(elephant, usque, elephant)));
    try expect(model.emission(findWord(model, "amicis").?) < 0);
}

test "suggestions recover attested continuations and respect requested length" {
    const model = Model.init();
    const usque = model.word(findWord(model, "usque").?).stem;
    const tandem = model.word(findWord(model, "tandem").?).stem;
    var out: [16]u32 = undefined;
    const count = model.suggest(usque, tandem, 7, &out);
    try expect(count > 0);
    try expectEqualStrings("abutere", model.word(out[0]).text);
    for (out[0..count]) |id| try expectEqual(@as(usize, 7), model.word(id).text.len);
    try expectEqual(@as(usize, 0), model.suggest(BOS, BOS, 100, &out));
    try expectEqual(@as(usize, 0), model.suggest(BOS, BOS, 3, out[0..0]));
}

const std = @import("std");
