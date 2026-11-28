//! Bounded stochastic beam decoding with paragraph bindings and document recency.
allocator: Allocator,
model: Model,
random: std.Random.DefaultPrng,
cumulative: []f64,
emissions: []f64,
uses: []Use,
position: u64 = 0,

const Decoder = @This();
const BEAM_WIDTH = 8;
const LOOKAHEAD = 4;
const CANDIDATE_COUNT = 24;
const UNBOUND = std.math.maxInt(u32);
const SYNTHETIC = UNBOUND - 1;
const FREE = std.math.maxInt(usize);
const HALF_LIFE = 128.0;

const Use = struct { count: f64 = 0, position: u64 = 0 };
const Binding = struct { id: u32 = UNBOUND, text: []const u8 = "" };
const Beam = struct {
    ids: [LOOKAHEAD]u32 = @splat(UNBOUND),
    score: f64 = 0,
    prev2: u32 = model_module.BOS,
    prev: u32 = model_module.BOS,
};

/// Initialize one document's random stream and lazily decaying repetition history.
pub fn init(allocator: Allocator, seed: u64) !Decoder {
    const model = Model.init();
    const cumulative = try allocator.alloc(f64, model.wordCount());
    errdefer allocator.free(cumulative);
    const emissions = try allocator.alloc(f64, model.wordCount());
    errdefer allocator.free(emissions);
    const uses = try allocator.alloc(Use, model.wordCount());
    @memset(uses, .{});
    var total: f64 = 0;
    for (cumulative, 0..) |*entry, id| {
        total += @sqrt(@as(f64, @floatFromInt(model.word(@intCast(id)).count)));
        entry.* = total;
        emissions[id] = model.emission(@intCast(id));
    }
    return .{ .allocator = allocator, .model = model, .random = .init(seed), .cumulative = cumulative, .emissions = emissions, .uses = uses };
}

/// Release the document's sampling index and repetition history.
pub fn deinit(decoder: *Decoder) void {
    decoder.allocator.free(decoder.cumulative);
    decoder.allocator.free(decoder.emissions);
    decoder.allocator.free(decoder.uses);
}

/// Transform one paragraph, resetting source bindings but retaining document history.
pub fn paragraph(decoder: *Decoder, input: []const u8, output: *std.Io.Writer) !void {
    var arena_state = std.heap.ArenaAllocator.init(decoder.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const tokens = try text.tokenize(arena, input);
    if (tokens.len == 0) return output.writeAll(input);
    const classes = try arena.alloc(usize, tokens.len);
    var keys: std.StringHashMapUnmanaged(usize) = .empty;
    var bindings: std.ArrayList(Binding) = .empty;
    for (tokens, classes) |token, *class| {
        if (function_words.contains(token.key)) {
            class.* = FREE;
        } else {
            const entry = try keys.getOrPut(arena, token.key);
            if (!entry.found_existing) {
                entry.value_ptr.* = bindings.items.len;
                try bindings.append(arena, .{});
            }
            class.* = entry.value_ptr.*;
        }
    }

    var cursor: usize = 0;
    var offset: usize = 0;
    var prev2 = model_module.BOS;
    var prev = model_module.BOS;
    while (offset < tokens.len) {
        const depth = @min(LOOKAHEAD, tokens.len - offset);
        var beams: [BEAM_WIDTH]Beam = undefined;
        beams[0] = .{ .prev2 = prev2, .prev = prev };
        var beam_count: usize = 1;
        for (0..depth) |step| {
            const index = offset + step;
            const token = tokens[index];
            var next: [BEAM_WIDTH]Beam = undefined;
            var next_count: usize = 0;
            for (beams[0..beam_count]) |beam| {
                const state = decoder.model.prepare(beam.prev2, beam.prev);
                var bound: u32 = UNBOUND;
                if (classes[index] != FREE) {
                    bound = bindings.items[classes[index]].id;
                    if (bound == UNBOUND) {
                        for (0..step) |earlier| {
                            if (classes[offset + earlier] == classes[index]) {
                                bound = beam.ids[earlier];
                                break;
                            }
                        }
                    }
                }
                var proposals: [CANDIDATE_COUNT]u32 = undefined;
                const candidate_count = if (bound != UNBOUND) count: {
                    proposals[0] = bound;
                    break :count 1;
                } else decoder.candidates(state, token.width, &proposals);
                for (proposals[0..candidate_count]) |id| {
                    var choice = beam;
                    choice.ids[step] = id;
                    if (id != SYNTHETIC) {
                        const word = decoder.model.word(id);
                        choice.score += state.transition(word.stem) + 0.35 * decoder.emissions[id];
                        const use = decoder.uses[id];
                        var recent = use.count * @exp2(-@as(f64, @floatFromInt(decoder.position + step - use.position)) / HALF_LIFE);
                        for (beam.ids[0..step]) |earlier| {
                            if (earlier == id) recent += 1;
                        }
                        choice.score -= 2.0 * @log(1.0 + recent);
                        if (std.mem.eql(u8, word.text, token.key)) choice.score -= 3.0;
                        choice.prev2 = beam.prev;
                        choice.prev = word.stem;
                    } else {
                        choice.prev2 = model_module.BOS;
                        choice.prev = model_module.BOS;
                    }
                    retain(&next, &next_count, choice);
                }
            }
            beams = next;
            beam_count = next_count;
        }
        const selected = decoder.sampleBeam(beams[0..beam_count]);
        for (selected.ids[0..depth], 0..) |id, step| {
            const index = offset + step;
            const token = tokens[index];
            const class = classes[index];
            const replacement = if (class != FREE and bindings.items[class].id != UNBOUND)
                bindings.items[class].text
            else if (id == SYNTHETIC)
                try decoder.compound(arena, token.width)
            else
                decoder.model.word(id).text;
            if (class != FREE) bindings.items[class] = .{ .id = id, .text = replacement };
            try output.writeAll(input[cursor..token.start]);
            try text.renderReplacement(input[token.start..token.end], replacement, output);
            cursor = token.end;
            if (id != SYNTHETIC) {
                const use = &decoder.uses[id];
                use.count = use.count * @exp2(-@as(f64, @floatFromInt(decoder.position - use.position)) / HALF_LIFE) + 1.0;
                use.position = decoder.position;
            }
            decoder.position += 1;
        }
        prev2 = selected.prev2;
        prev = selected.prev;
        offset += depth;
    }
    try output.writeAll(input[cursor..]);
}

fn candidates(decoder: *Decoder, state: Model.State, width: usize, result: *[CANDIDATE_COUNT]u32) usize {
    const range = decoder.model.candidates(width);
    if (range.start == range.end) {
        result[0] = SYNTHETIC;
        return 1;
    }
    var count = state.suggest(width, result[0..12]);
    for (0..CANDIDATE_COUNT) |_| {
        const id = decoder.sampleWord(range.start, range.end);
        var exists = false;
        for (result[0..count]) |existing| {
            if (existing == id) {
                exists = true;
                break;
            }
        }
        if (!exists) {
            result[count] = id;
            count += 1;
        }
        if (count == result.len) break;
    }
    return count;
}

fn sampleWord(decoder: *Decoder, start: u32, end: u32) u32 {
    const base = if (start == 0) 0 else decoder.cumulative[start - 1];
    const target = base + decoder.random.random().float(f64) * (decoder.cumulative[end - 1] - base);
    var low = start;
    var high = end - 1;
    while (low < high) {
        const mid = low + (high - low) / 2;
        if (decoder.cumulative[mid] <= target) low = mid + 1 else high = mid;
    }
    return low;
}

fn sampleBeam(decoder: *Decoder, beams: []const Beam) Beam {
    var weights: [BEAM_WIDTH]f64 = undefined;
    var total: f64 = 0;
    for (beams, 0..) |beam, i| {
        weights[i] = @exp((beam.score - beams[0].score) / 0.9);
        total += weights[i];
    }
    var draw = decoder.random.random().float(f64) * total;
    for (beams, 0..) |beam, i| {
        draw -= weights[i];
        if (draw <= 0) return beam;
    }
    return beams[beams.len - 1];
}

fn retain(beams: *[BEAM_WIDTH]Beam, count: *usize, choice: Beam) void {
    var low: usize = 0;
    var high = count.*;
    while (low < high) {
        const mid = low + (high - low) / 2;
        if (beams[mid].score >= choice.score) low = mid + 1 else high = mid;
    }
    if (low == BEAM_WIDTH) return;
    const new_count = @min(count.* + 1, BEAM_WIDTH);
    var i = new_count - 1;
    while (i > low) : (i -= 1) beams[i] = beams[i - 1];
    beams[low] = choice;
    count.* = new_count;
}

fn compound(decoder: *Decoder, allocator: Allocator, width: usize) ![]const u8 {
    const result = try allocator.alloc(u8, width);
    var offset: usize = 0;
    while (offset < width) {
        var length = @min(width - offset, 12);
        var range = decoder.model.candidates(length);
        while (range.start == range.end and length > 1) {
            length -= 1;
            range = decoder.model.candidates(length);
        }
        if (range.start == range.end) {
            @memset(result[offset..], 'a');
            break;
        }
        const word = decoder.model.word(decoder.sampleWord(range.start, range.end));
        @memcpy(result[offset..][0..word.text.len], word.text);
        offset += word.text.len;
    }
    return result;
}

//| Tests

const expect = std.testing.expect;
const expectEqualStrings = std.testing.expectEqualStrings;

fn decoded(decoder: *Decoder, input: []const u8) ![]u8 {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    errdefer output.deinit();
    try decoder.paragraph(input, &output.writer);
    return output.toOwnedSlice();
}

test "paragraph bindings preserve repeated content and exact case masks" {
    var decoder = try init(std.testing.allocator, 42);
    defer decoder.deinit();
    const result = try decoded(&decoder, "Widget WIDGET WiDgEt; widget.");
    defer std.testing.allocator.free(result);
    try expect(result.len == 29);
    for (result[0..6], result[22..28]) |title, lower| try expect(std.ascii.toLower(title) == lower);
    for (result[22..28], result[7..13]) |lower, upper| try expect(std.ascii.toUpper(lower) == upper);
    const mask = "WiDgEt";
    for (result[22..28], result[14..20], mask) |lower, mixed, source| {
        try expect(mixed == if (std.ascii.isUpper(source)) std.ascii.toUpper(lower) else lower);
    }
}

test "seeded document decoding is reproducible and leaves gaps intact" {
    var first = try init(std.testing.allocator, 123);
    defer first.deinit();
    var second = try init(std.testing.allocator, 123);
    defer second.deinit();
    const input = "Hello,\tworld! 123 — 中文 🧑‍🚀\n";
    const a = try decoded(&first, input);
    defer std.testing.allocator.free(a);
    const b = try decoded(&second, input);
    defer std.testing.allocator.free(b);
    try expectEqualStrings(a, b);
    try expectEqualStrings(",\t", a[5..7]);
    try expectEqualStrings(input[12..], a[12..]);
}

test "unattested long words still replace every letter with equal width" {
    var decoder = try init(std.testing.allocator, 1);
    defer decoder.deinit();
    const input = &@as([300]u8, @splat('x'));
    const result = try decoded(&decoder, input);
    defer std.testing.allocator.free(result);
    try expect(result.len == input.len);
    try expect(!std.mem.eql(u8, input, result));
    for (result) |byte| try expect(std.ascii.isLower(byte));
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");
const function_words = @import("function_words.zig");
const model_module = @import("model.zig");
const Model = model_module.Model;
