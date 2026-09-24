//! Streaming command-line interface for shape-preserving Ciceronian nonsense.
const std = @import("std");
const Decoder = @import("Decoder.zig");
const text = @import("text.zig");
const function_words = @import("function_words.zig");
const model = @import("model.zig");

const help =
    \\Usage: sicero [--seed N] [FILE|-]
    \\
    \\Replace Latin-script words with Ciceronian nonsense of the same grapheme
    \\length and case pattern. Read stdin when FILE is omitted or '-'.
    \\Punctuation, whitespace, numbers, and other scripts pass through unchanged.
    \\Interior apostrophes count as one replaceable position in a word.
    \\
    \\  --seed N    Reproduce output with an unsigned 64-bit random seed
    \\  -h, --help  Show this help
    \\  --version   Show the version
    \\
;

/// Run the CLI with Zig's supplied allocator and I/O implementation.
pub fn main(init: std.process.Init) !void {
    run(init) catch |err| {
        var buffer: [512]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, "sicero: {s}\n", .{@errorName(err)}) catch "sicero: error\n";
        std.Io.File.stderr().writeStreamingAll(init.io, message) catch {};
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = parseArgs(args[1..]) catch |err| {
        try std.Io.File.stderr().writeStreamingAll(init.io, help);
        return err;
    };
    switch (options.action) {
        .help => return std.Io.File.stdout().writeStreamingAll(init.io, help),
        .version => return std.Io.File.stdout().writeStreamingAll(init.io, "sicero 0.0.1\n"),
        .transform => {},
    }
    const file = if (options.path) |path| try std.Io.Dir.cwd().openFile(init.io, path, .{}) else std.Io.File.stdin();
    defer if (options.path != null) file.close(init.io);
    var entropy: [8]u8 = undefined;
    const seed = options.seed orelse seed: {
        init.io.random(&entropy);
        break :seed std.mem.readInt(u64, &entropy, .little);
    };
    var decoder = try Decoder.init(init.gpa, seed);
    defer decoder.deinit();
    var output_buffer: [8192]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &output_buffer);
    var stream = Stream.init(init.gpa, &decoder, &output.interface);
    defer stream.deinit();
    var input_buffer: [16384]u8 = undefined;
    while (true) {
        const count = file.readStreaming(init.io, &.{&input_buffer}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (count == 0) continue;
        try stream.feed(input_buffer[0..count]);
    }
    try stream.finish();
    try output.interface.flush();
}

const Options = struct {
    seed: ?u64 = null,
    path: ?[]const u8 = null,
    action: enum { transform, help, version } = .transform,
};

fn parseArgs(args: []const []const u8) !Options {
    var options: Options = .{};
    var positional = false;
    var have_path = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (!positional and std.mem.eql(u8, arg, "--")) {
            positional = true;
        } else if (!positional and (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h"))) {
            options.action = .help;
        } else if (!positional and std.mem.eql(u8, arg, "--version")) {
            options.action = .version;
        } else if (!positional and std.mem.eql(u8, arg, "--seed")) {
            i += 1;
            if (i == args.len) return error.MissingSeed;
            options.seed = std.fmt.parseInt(u64, args[i], 10) catch return error.InvalidSeed;
        } else if (!positional and arg.len > 1 and arg[0] == '-') {
            return error.UnknownOption;
        } else {
            if (have_path) return error.TooManyFiles;
            have_path = true;
            options.path = if (std.mem.eql(u8, arg, "-")) null else arg;
        }
    }
    return options;
}

const Stream = struct {
    allocator: std.mem.Allocator,
    decoder: *Decoder,
    output: *std.Io.Writer,
    pending: std.ArrayList(u8) = .empty,
    line_start: usize = 0,
    line_blank: bool = true,
    after_cr: bool = false,

    fn init(allocator: std.mem.Allocator, decoder: *Decoder, output: *std.Io.Writer) Stream {
        return .{ .allocator = allocator, .decoder = decoder, .output = output };
    }

    fn deinit(stream: *Stream) void {
        stream.pending.deinit(stream.allocator);
    }

    fn feed(stream: *Stream, input: []const u8) !void {
        for (input) |byte| {
            if (stream.after_cr) {
                stream.after_cr = false;
                if (byte == '\n') {
                    if (stream.pending.items.len == 0) {
                        try stream.output.writeByte(byte);
                        try stream.output.flush();
                    } else {
                        try stream.pending.append(stream.allocator, byte);
                        stream.line_start = stream.pending.items.len;
                    }
                    continue;
                }
            }
            try stream.pending.append(stream.allocator, byte);
            if (byte == '\r') {
                stream.after_cr = true;
                try stream.endLine();
            } else if (byte == '\n') {
                try stream.endLine();
            } else if (byte != ' ' and byte != '\t') {
                stream.line_blank = false;
            }
        }
    }

    fn endLine(stream: *Stream) !void {
        if (stream.line_blank or thematicBreak(stream.pending.items[stream.line_start..])) {
            try stream.decoder.paragraph(stream.pending.items[0..stream.line_start], stream.output);
            try stream.output.writeAll(stream.pending.items[stream.line_start..]);
            try stream.output.flush();
            stream.pending.clearRetainingCapacity();
        }
        stream.line_start = stream.pending.items.len;
        stream.line_blank = true;
    }

    fn finish(stream: *Stream) !void {
        try stream.decoder.paragraph(stream.pending.items, stream.output);
        stream.pending.clearRetainingCapacity();
    }
};

fn thematicBreak(line: []const u8) bool {
    const trimmed = std.mem.trim(u8, line, " \t\r\n");
    if (trimmed.len < 3) return false;
    const marker = trimmed[0];
    if (marker != '-' and marker != '*' and marker != '_') return false;
    var count: usize = 0;
    for (trimmed) |byte| {
        if (byte == marker) {
            count += 1;
        } else if (byte != ' ' and byte != '\t') {
            return false;
        }
    }
    return count >= 3;
}

comptime {
    std.testing.refAllDecls(Decoder);
    std.testing.refAllDecls(text);
    std.testing.refAllDecls(function_words);
    std.testing.refAllDecls(model);
}

//| Tests

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

fn streamed(input: []const u8, chunk: usize) ![]u8 {
    var decoder = try Decoder.init(std.testing.allocator, 42);
    defer decoder.deinit();
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    errdefer output.deinit();
    var stream = Stream.init(std.testing.allocator, &decoder, &output.writer);
    defer stream.deinit();
    var offset: usize = 0;
    while (offset < input.len) {
        const end = @min(offset + chunk, input.len);
        try stream.feed(input[offset..end]);
        offset = end;
    }
    try stream.finish();
    return output.toOwnedSlice();
}

test "stream boundaries preserve CRLF blank lines and split UTF-8" {
    const input = "Café widget\r\nWIDGET café\r\n \t\r\nNext paragraph!\n\nLast.";
    const whole = try streamed(input, input.len);
    defer std.testing.allocator.free(whole);
    const bytes = try streamed(input, 1);
    defer std.testing.allocator.free(bytes);
    try expectEqualStrings(whole, bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\r\n \t\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "!\n\n") != null);
}

test "empty and non-Latin streams pass through byte-for-byte" {
    for ([_][]const u8{ "", "\n\n \t\r\n", "123 — Ελληνικά 中文\xFF\n", "\r\r\n" }) |input| {
        const result = try streamed(input, 1);
        defer std.testing.allocator.free(result);
        try expectEqualStrings(input, result);
    }
}

test "thematic breaks reset paragraph bindings like blank lines" {
    const paragraph = "The curious widget crossed the workshop. Widget WIDGET!";
    inline for (.{ "\n", "\r\n", "\r" }) |ending| {
        const source = paragraph ++ ending;
        const blank = try streamed(source ++ ending ++ source, 1);
        defer std.testing.allocator.free(blank);
        try std.testing.expect(!std.mem.eql(u8, blank[0..source.len], blank[source.len + ending.len ..]));
        inline for (.{ "---", "-----", "***", "___", " * * * ", "\t- - -\t" }) |rule| {
            const separator = rule ++ ending ++ "905" ++ ending ++ rule ++ ending;
            const input = source ++ separator ++ source;
            const whole = try streamed(input, input.len);
            defer std.testing.allocator.free(whole);
            const bytes = try streamed(input, 1);
            defer std.testing.allocator.free(bytes);
            try expectEqualStrings(whole, bytes);
            try expectEqualStrings(blank[0..source.len], bytes[0..source.len]);
            try expectEqualStrings(separator, bytes[source.len..][0..separator.len]);
            try expectEqualStrings(blank[source.len + ending.len ..], bytes[source.len + separator.len ..]);
        }
    }
}

test "inline markup and short or mixed markers are not thematic breaks" {
    for ([_][]const u8{ "", "-", "--", "**", "__", "-*-", "--- text", "word---", "***emphasis***", "___word___" }) |line| {
        try std.testing.expect(!thematicBreak(line));
    }
}

test "argument errors and explicit paths" {
    const options = try parseArgs(&.{ "--seed", "17", "--", "-document" });
    try expectEqual(@as(?u64, 17), options.seed);
    try expectEqualStrings("-document", options.path.?);
    try expectError(error.MissingSeed, parseArgs(&.{"--seed"}));
    try expectError(error.InvalidSeed, parseArgs(&.{ "--seed", "-1" }));
    try expectError(error.UnknownOption, parseArgs(&.{"--wat"}));
    try expectError(error.TooManyFiles, parseArgs(&.{ "-", "-" }));
}
