//! That a walk over a text takes steps in proportion to its length, whatever the text is made of:
//! of three stretches alike the third costs no more than the second. The first may cost less, until
//! a text is as deep as the rules follow it.
const std = @import("std");
const xenoglyph = @import("../xenoglyph.zig");
const Count = @import("count.zig").Count;
const bidi = xenoglyph.bidi;
const testing = std.testing;

const Walk = struct {
    name: []const u8,
    run: *const fn (text: []const u8) void,
};

fn forward(comptime Iterator: type) *const fn ([]const u8) void {
    return struct {
        fn run(text: []const u8) void {
            var it: Iterator = .init(text);
            while (it.nextSpan() != null) {}
        }
    }.run;
}

fn backward(comptime Iterator: type) *const fn ([]const u8) void {
    return struct {
        fn run(text: []const u8) void {
            var it: Iterator = .initAt(text, .fromRaw(text.len));
            while (it.prevSpan() != null) {}
        }
    }.run;
}

/// Each paragraph resolved, and shown as one line.
fn paragraphs(comptime options: bidi.Options) *const fn ([]const u8) void {
    return struct {
        fn run(text: []const u8) void {
            var levels: [longest]bidi.Level = undefined;
            var scratch: [longest]bidi.Scratch = undefined;
            var runs: [longest]bidi.Run = undefined;
            var at: xenoglyph.Bytes = .fromRaw(0);
            while (at.compare(.fromRaw(text.len)) == .lt) {
                const p: bidi.Paragraph = .resolve(text, at, options, .{ .levels = &levels, .scratch = &scratch });
                _ = p.line(p.span, &runs);
                at = p.span.end;
            }
        }
    }.run;
}

/// The first code point of each value `of` gives, after those `out` starts with, `given` of them.
fn eachKind(out: []u21, given: usize, comptime of: anytype) []const u21 {
    const Kind = @typeInfo(@TypeOf(of)).@"fn".return_type.?;
    var seen: std.EnumSet(Kind) = .empty;
    var n = given;
    var cp: u21 = 0;
    while (cp < 0x20000) : (cp += 1) {
        if (cp >= 0xd800 and cp < 0xe000) continue;
        const kind = of(cp);
        if (seen.contains(kind)) continue;
        seen.insert(kind);
        out[n] = cp;
        n += 1;
    }
    return out[0..n];
}

/// How a text is made of three code points: all three again and again; the second again and again
/// between the others; the first again and again, the second, and the third as often as the
/// first; or that last one again and again, `depth` deep, once for every `apart` of the times.
const Shape = enum { repeated, run, nest, nests };

const depth = 31;
const apart = 2;
/// The most bytes a text of these takes: three code points so many times over, or as many `depth` deep.
const longest = @max(most_times * 3, most_times / apart * (2 * depth + 1)) * 4;
const most_times = 3 * 128;

fn write(buffer: []u8, shape: Shape, three: [3]u21, times: usize) []const u8 {
    var text: Text = .{ .buffer = buffer };
    switch (shape) {
        .repeated => for (0..times) |_| for (three) |cp| text.add(cp, 1),
        .run => {
            text.add(three[0], 1);
            text.add(three[1], times);
            text.add(three[2], 1);
        },
        .nest => {
            text.add(three[0], times);
            text.add(three[1], 1);
            text.add(three[2], times);
        },
        .nests => for (0..@divExact(times, apart)) |_| {
            text.add(three[0], depth);
            text.add(three[1], 1);
            text.add(three[2], depth);
        },
    }
    return buffer[0..text.len];
}

const Text = struct {
    buffer: []u8,
    len: usize = 0,

    fn add(t: *Text, cp: u21, times: usize) void {
        for (0..times) |_| t.len += std.unicode.utf8Encode(cp, t.buffer[t.len..]) catch unreachable; // safe: no kind is a surrogate
    }
};

fn steps(walk: Walk, text: []const u8) !usize {
    var count: Count = .{ .point = "walk_step" };
    try count.start();
    walk.run(text);
    return count.stop();
}

/// Texts of every three of `kinds`, or of about `most` such threes, spread over all; `times` is
/// past every depth the rules stop at.
fn linear(walks: []const Walk, kinds: []const u21, times: usize, most: usize) !void {
    const all = kinds.len * kinds.len * kinds.len;
    var stride = @max(1, all / most);
    while (std.math.gcd(stride, kinds.len) != 1) stride += 1;
    var buffers: [3][longest]u8 = undefined;
    var total: usize = 0;
    var i: usize = 0;
    while (i < all) : (i += stride) {
        const three: [3]u21 = .{ kinds[i % kinds.len], kinds[(i / kinds.len) % kinds.len], kinds[i / kinds.len / kinds.len] };
        for (std.enums.values(Shape)) |shape| {
            var texts: [3][]const u8 = undefined;
            for (&texts, &buffers, 1..) |*text, *buffer, n| text.* = write(buffer, shape, three, n * times);
            for (walks) |walk| {
                var took: [3]usize = undefined;
                for (&took, texts) |*n, text| n.* = try steps(walk, text);
                total += took[0];
                // The ends of a text may cost a few more.
                if (took[2] <= took[1] + (took[1] -| took[0]) + 16) continue;
                std.debug.print("{s}, {t} {any}: {any} steps over one, two and three times the text\n", .{ walk.name, shape, three, took });
                return error.TestUnexpectedResult;
            }
        }
    }
    // Two ASCII code points are clusters without a step; nothing else goes uncounted.
    try testing.expect(total > 0);
}

test "words, sentences, lines and clusters take no more steps over a later stretch of a text than over an earlier one" {
    var kinds: [64]u21 = undefined;
    kinds[0] = 0x1f469; // an emoji, which WB3c and GB11 read beside a joiner
    kinds[1] = 0x5d0; // a right-to-left letter
    try linear(&.{
        .{ .name = "words", .run = forward(xenoglyph.word.Iterator) },
        .{ .name = "words back", .run = backward(xenoglyph.word.Iterator) },
    }, eachKind(&kinds, 2, xenoglyph.properties.wordBreak), 48, 1500);
    try linear(&.{
        .{ .name = "sentences", .run = forward(xenoglyph.sentence.Iterator) },
        .{ .name = "sentences back", .run = backward(xenoglyph.sentence.Iterator) },
    }, eachKind(&kinds, 2, xenoglyph.properties.sentenceBreak), 48, 1500);
    try linear(&.{
        .{ .name = "clusters", .run = forward(xenoglyph.grapheme.Iterator(.{})) },
        .{ .name = "clusters back", .run = backward(xenoglyph.grapheme.Iterator(.{})) },
    }, eachKind(&kinds, 2, xenoglyph.properties.graphemeBreak), 48, 1500);
    try linear(&.{
        .{ .name = "lines", .run = forward(xenoglyph.line.Iterator(.{})) },
        .{ .name = "lines, any two", .run = forward(xenoglyph.line.Iterator(.{ .words = .break_all })) },
        .{ .name = "lines, words kept", .run = forward(xenoglyph.line.Iterator(.{ .words = .keep_all })) },
    }, eachKind(&kinds, 2, xenoglyph.properties.lineBreak), 48, 1500);
}

test "a paragraph's levels and its line take no more steps over a later stretch of a text than over an earlier one" {
    var kinds: [64]u21 = undefined;
    const brackets = [_]u21{ '(', ')', '[', ']' };
    kinds[0..brackets.len].* = brackets;
    // Past the 125 levels and the 63 brackets the rules follow, and half of it past the 63 embeddings
    // that reach that level, in the first stretch already; isolates nest on.
    try linear(&.{
        .{ .name = "bidi", .run = paragraphs(.{}) },
        .{ .name = "bidi, right to left", .run = paragraphs(.{ .direction = .rtl }) },
    }, eachKind(&kinds, brackets.len, xenoglyph.properties.bidiClass), 128, 1500);
}
