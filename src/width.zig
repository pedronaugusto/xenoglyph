//! How many terminal cells text takes.
//!
//! Unicode does not define this; terminals do, and this file states the
//! model it follows, one rule at a time. A code point's columns
//! (`codepoint`):
//!
//! 1. 0 for a control (Cc), a surrogate (Cs), and the line and paragraph
//!    separators (Zl, Zp): a terminal acts on a control or drops it, and
//!    draws nothing for it.
//! 2. 1 for U+00AD SOFT HYPHEN, which terminals draw as a hyphen.
//! 3. 0 for every other Default_Ignorable_Code_Point: joiners, variation
//!    selectors, tags, the Hangul fillers, invisible format characters.
//! 4. 0 for a nonspacing (Mn) or enclosing (Me) mark, which draws over the
//!    character before it.
//! 5. 0 for a Hangul medial vowel or final consonant
//!    (Grapheme_Cluster_Break V or T), which joins the syllable before it.
//! 6. 2 for East_Asian_Width Wide or Fullwidth (UAX #11), the emoji with
//!    emoji presentation among them.
//! 7. 2 for a regional indicator, which emoji fonts draw as a wide letter.
//! 8. 1 for everything else: spacing marks, unassigned and private-use code
//!    points included. East_Asian_Width Ambiguous is 1, or 2 with
//!    `.ambiguous = .wide`, as terminals in East Asian locales count it.
//!
//! A grapheme cluster's columns (`cluster`) are 0, 1 or 2: its first code
//! point's columns, then for each code point after it:
//!
//! - U+FE0F (VS16) after a code point that has emoji variation sequences
//!   (emoji-variation-sequences.txt) asks for emoji presentation: 2.
//! - U+FE0E (VS15) after such a code point asks for text presentation: 1.
//! - A variation selector after anything else is ignored.
//! - An emoji modifier (a skin tone) makes an emoji modifier sequence, which
//!   UTS #51 shows with emoji presentation: 2, whether the base alone is
//!   text by default (U+1F590) or emoji.
//! - Any other code point with columns of its own (a spacing mark, a second
//!   Hangul leading consonant, the emoji after a ZWJ) makes the cluster 2.
//! - A code point of no columns makes no change.
//!
//! So a family emoji, a flag, a keycap and a skin-toned hand are 2, `é`
//! decomposed is 1, a Devanagari conjunct is 2, and `☁︎` (with VS15) is 1.
//! A string's columns are the sum of its clusters'. By default the clusters
//! are cut as UTS #51 shows emoji: a skin tone after anything but a
//! modifier base stands alone, as a 2-column swatch.
//!
//! A terminal that measures by code point (wcwidth, mode 2027 off) is
//! `.method = .codepoint`: the sum of the code points' columns.
//!
//! `prefix` and `suffix` cut a text to a width and `fit` writes it in a
//! field of one. By either method a cut falls between clusters.
const std = @import("std");
const aegis = @import("aegis");
const classes = @import("classes.zig");
const grapheme = @import("grapheme.zig");
const records = @import("records.zig");
const domains = @import("domains.zig");

/// A number of terminal columns.
pub const Columns = domains.Columns;

const Cluster = classes.Cluster;

pub const Options = struct {
    /// East_Asian_Width Ambiguous: `.narrow` (1) or `.wide` (2).
    ambiguous: Ambiguous = .narrow,
    /// By cluster, or by code point as `wcwidth(3)` measures.
    method: Method = .cluster,
    /// How `string` cuts clusters.
    rules: grapheme.Rules = .{ .modifiers = .after_base },

    pub const Ambiguous = enum { narrow, wide };
    pub const Method = enum { cluster, codepoint };
};

inline fn columnsOf(record: Cluster, comptime options: Options) u2 {
    if (options.ambiguous == .wide and record.ambiguous and record.width == 1) return 2;
    return record.width;
}

/// The columns of one code point standing alone, by the rules above.
pub fn codepoint(cp: u21, comptime options: Options) Columns {
    return .fromRaw(columnsOf(records.cluster(cp), options));
}

/// One cluster's width as it grows: give it each of the cluster's code
/// points in order.
const Measure = struct {
    columns: u2,
    /// The record index of the last code point that counted.
    previous: u8,

    /// Each record's columns, worked out once for the options.
    fn table(comptime options: Options) *const [records.cluster_records.len]u2 {
        return &struct {
            const columns = blk: {
                var c: [records.cluster_records.len]u2 = undefined;
                for (&c, records.cluster_records) |*x, r| x.* = columnsOf(@bitCast(r), options);
                break :blk c;
            };
        }.columns;
    }

    inline fn start(index: u8, comptime options: Options) Measure {
        return .{ .columns = table(options)[index], .previous = index };
    }

    inline fn add(m: *Measure, cp: u21, index: u8, comptime options: Options) void {
        if (cp == 0xfe0f or cp == 0xfe0e) {
            if (!records.clusterRecord(m.previous).variation_base) return;
            m.columns = if (cp == 0xfe0f) 2 else 1;
        } else if (table(options)[index] != 0) {
            m.columns = 2;
        }
        m.previous = index;
    }
};

/// The columns of `bytes` taken as one grapheme cluster, whatever its
/// boundaries: 0, 1 or 2. Empty is 0.
pub fn cluster(bytes: []const u8, comptime options: Options) Columns {
    if (bytes.len == 0) return .fromRaw(0);
    const first = records.read(bytes);
    var m: Measure = .start(first.index, options);
    var at: usize = first.len;
    while (at < bytes.len) {
        const n = records.read(bytes[at..]);
        m.add(n.code_point, n.index, options);
        at += n.len;
    }
    return .fromRaw(m.columns);
}

/// The columns of a string: the sum of its clusters' by `options.rules`,
/// or of its code points' with `.method = .codepoint`.
pub fn string(bytes: []const u8, comptime options: Options) Columns {
    var total: usize = 0;
    var at: usize = 0;
    // Printable ASCII is a column a byte by either method, and a cluster of
    // one byte unless something after it joins it.
    while (at < bytes.len) {
        const b = bytes[at];
        if (b < 0x20 or b > 0x7e) break;
        if (at + 1 < bytes.len and bytes[at + 1] >= 0x80) break;
        total += 1;
        at += 1;
    }
    if (at == bytes.len) return .fromRaw(total);
    switch (options.method) {
        .codepoint => {
            while (at < bytes.len) {
                const n = records.read(bytes[at..]);
                total += columnsOf(records.clusterRecord(n.index), options);
                at += n.len;
            }
        },
        .cluster => {
            var breaker: grapheme.Breaker(options.rules) = .{};
            const first = records.read(bytes[at..]);
            _ = breaker.nextIndex(first.index);
            var m: Measure = .start(first.index, options);
            at += first.len;
            while (at < bytes.len) {
                // After an ASCII code point, an ASCII byte followed by another is
                // a cluster of its own (but LF after CR): no rule joins it to
                // either neighbour.
                const previous = bytes[at - 1];
                if (previous < 0x80 and bytes[at] < 0x80 and at + 1 < bytes.len and bytes[at + 1] < 0x80 and
                    !(options.rules.controls == .separate and previous == '\r' and bytes[at] == '\n'))
                {
                    total += m.columns;
                    m = .start(records.ascii_cluster_indexes[bytes[at]], options);
                    breaker.afterAscii(bytes[at]);
                    at += 1;
                    continue;
                }
                const n = records.read(bytes[at..]);
                if (breaker.nextIndex(n.index)) {
                    total += m.columns;
                    m = .start(n.index, options);
                } else {
                    m.add(n.code_point, n.index, options);
                }
                at += n.len;
            }
            total += m.columns;
        },
    }
    return .fromRaw(total);
}

/// A part of a text, and the columns it takes.
pub const Part = struct {
    span: domains.Span,
    columns: Columns,
};

/// The longest start of `bytes` that takes no more than `room` columns, in
/// whole clusters by `options.rules`. A cluster of two columns with one left
/// is not in it, so it can be a column short of `room`. The text is read no
/// further than the first cluster that does not fit; clusters of no columns
/// (a line break or another control among them) always do.
pub fn prefix(bytes: []const u8, room: Columns, comptime options: Options) Part {
    var it: grapheme.Iterator(options.rules) = .init(bytes);
    var left = room;
    while (true) {
        const start = it.offset();
        const span = it.nextSpan() orelse return partOf(.{ .start = .fromRaw(0), .end = start }, room, left);
        left = without(left, span.of(bytes), options) orelse return partOf(.{ .start = .fromRaw(0), .end = start }, room, left);
    }
}

/// The longest end of `bytes` that takes no more than `room` columns, in
/// whole clusters by `options.rules`: `prefix` from the other end, read back
/// no further than the first cluster that does not fit.
pub fn suffix(bytes: []const u8, room: Columns, comptime options: Options) Part {
    const end: domains.Bytes = .fromRaw(bytes.len);
    var it: grapheme.Iterator(options.rules) = .initAt(bytes, end);
    var left = room;
    while (true) {
        const start = it.offset();
        const span = it.prevSpan() orelse return partOf(.{ .start = start, .end = end }, room, left);
        left = without(left, span.of(bytes), options) orelse return partOf(.{ .start = start, .end = end }, room, left);
    }
}

/// `left` less the columns of `one`, a cluster, or null where it does not fit.
fn without(left: Columns, one: []const u8, comptime options: Options) ?Columns {
    const taken = switch (options.method) {
        .cluster => cluster(one, options),
        .codepoint => string(one, options),
    };
    return difference(left, taken);
}

fn difference(a: Columns, b: Columns) ?Columns {
    if (a.compare(b) == .lt) return null;
    return a.sub(b) catch aegis.assert.never("the columns taken are no more than there are");
}

fn partOf(span: domains.Span, room: Columns, left: Columns) Part {
    return .{ .span = span, .columns = difference(room, left) orelse aegis.assert.never("what is left is no more than the room") };
}

/// How `fit` puts a text in a field.
pub const Fit = struct {
    /// The end a text wider than the field loses.
    cut: End = .end,
    /// What stands where the text was cut, as "…". It takes its columns from
    /// the field, and is left out where it is wider than the field itself.
    mark: []const u8 = "",
    /// Where the spaces go that fill a field wider than the text.
    pad: Pad = .after,

    pub const End = enum { start, end };
    pub const Pad = enum {
        /// No spaces: the text takes what it takes, up to the field.
        none,
        /// The text at the left of the field.
        after,
        /// The text at the right.
        before,
        /// The text in the middle, the odd space after it.
        around,
    };
};

/// Writes `text` in a field `columns` wide: cut where it is wider, filled
/// with spaces where it is narrower, also by the column a wide cluster at the
/// cut leaves. Gives the columns written: `columns`, or with `.pad = .none`
/// as many as the text took. `text` is one line: a line break in it takes no
/// columns and is written as it is.
pub fn fit(w: *std.Io.Writer, text: []const u8, columns: Columns, how: Fit, comptime options: Options) std.Io.Writer.Error!Columns {
    var part = prefix(text, columns, options);
    var mark: []const u8 = "";
    if (!part.span.end.eql(.fromRaw(text.len))) {
        const room = difference(columns, string(how.mark, options));
        if (room != null) mark = how.mark;
        part = switch (how.cut) {
            .end => prefix(text, room orelse columns, options),
            .start => suffix(text, room orelse columns, options),
        };
    }
    const taken = part.columns.add(string(mark, options)) catch aegis.assert.never("the text was cut to leave the mark its columns");
    const spare: usize = if (how.pad == .none) 0 else (difference(columns, taken) orelse aegis.assert.never("the text was cut to the field")).raw();
    const before = switch (how.pad) {
        .none, .after => 0,
        .before => spare,
        .around => spare / 2,
    };
    try w.splatByteAll(' ', before);
    if (how.cut == .start) try w.writeAll(mark);
    try w.writeAll(part.span.of(text));
    if (how.cut == .end) try w.writeAll(mark);
    try w.splatByteAll(' ', spare - before);
    return if (how.pad == .none) taken else columns;
}

test "the model's examples" {
    const t = std.testing;
    try t.expectEqual(2, cluster("\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}", .{}).raw());
    try t.expectEqual(2, cluster("\u{1f1fa}\u{1f1f8}", .{}).raw());
    try t.expectEqual(2, cluster("1\u{fe0f}\u{20e3}", .{}).raw());
    try t.expectEqual(2, cluster("\u{1f44b}\u{1f3fd}", .{}).raw());
    try t.expectEqual(1, cluster("e\u{301}", .{}).raw());
    try t.expectEqual(2, cluster("\u{915}\u{94d}\u{937}", .{}).raw());
    try t.expectEqual(1, cluster("\u{2601}\u{fe0e}", .{}).raw());
    try t.expectEqual(2, cluster("\u{2601}\u{fe0f}", .{}).raw());
    try t.expectEqual(1, cluster("V\u{fe0f}", .{}).raw());
    try t.expectEqual(2, codepoint(0x4e00, .{}).raw());
    try t.expectEqual(1, codepoint(0xa1, .{}).raw());
    try t.expectEqual(2, codepoint(0xa1, .{ .ambiguous = .wide }).raw());
    try t.expectEqual(0, codepoint(0x200b, .{}).raw());
    try t.expectEqual(1, codepoint(0xad, .{}).raw());
    try t.expectEqual(5, string("hello", .{}).raw());
    try t.expectEqual(3, string("a\u{1f3fb}", .{}).raw());
    try t.expectEqual(2, string("a\u{1f3fb}", .{ .rules = .{} }).raw());
    try t.expectEqual(6, string("日本語", .{}).raw());
}

fn expectPart(want: []const u8, columns: usize, text: []const u8, got: Part) !void {
    try std.testing.expectEqualStrings(want, got.span.of(text));
    try std.testing.expectEqual(columns, got.columns.raw());
}

test "cutting to a width keeps whole clusters, from either end" {
    const text = "ae\u{301}\u{65e5}\u{672c}b";
    try expectPart("", 0, text, prefix(text, .fromRaw(0), .{}));
    try expectPart("ae\u{301}", 2, text, prefix(text, .fromRaw(2), .{}));
    // A wide cluster with one column left is not cut in half.
    try expectPart("ae\u{301}", 2, text, prefix(text, .fromRaw(3), .{}));
    try expectPart("ae\u{301}\u{65e5}", 4, text, prefix(text, .fromRaw(4), .{}));
    try expectPart(text, 7, text, prefix(text, .fromRaw(7), .{}));
    try expectPart(text, 7, text, prefix(text, .fromRaw(std.math.maxInt(usize)), .{}));
    try expectPart("b", 1, text, suffix(text, .fromRaw(2), .{}));
    try expectPart("\u{672c}b", 3, text, suffix(text, .fromRaw(3), .{}));
    try expectPart("e\u{301}\u{65e5}\u{672c}b", 6, text, suffix(text, .fromRaw(6), .{}));
    try expectPart(text, 7, text, suffix(text, .fromRaw(9), .{}));
    try expectPart("", 0, "", prefix("", .fromRaw(3), .{}));
    try expectPart("", 0, "", suffix("", .fromRaw(3), .{}));
    // What takes no column fits where nothing else does.
    try expectPart("a\u{200b}", 1, "a\u{200b}b", prefix("a\u{200b}b", .fromRaw(1), .{}));
    // Measured by code point, a family of three takes six columns and is
    // still kept or left whole.
    const family = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}";
    try expectPart(family, 2, family, prefix(family, .fromRaw(2), .{}));
    try expectPart("", 0, family, prefix(family, .fromRaw(5), .{ .method = .codepoint }));
    try expectPart(family, 6, family, suffix(family, .fromRaw(6), .{ .method = .codepoint }));
}

fn expectFit(want: []const u8, columns: usize, text: []const u8, field: usize, how: Fit) !void {
    var buffer: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    const got = try fit(&w, text, .fromRaw(field), how, .{});
    try std.testing.expectEqualStrings(want, w.buffered());
    try std.testing.expectEqual(columns, got.raw());
    // The columns it says are the columns of what it wrote.
    try std.testing.expectEqual(.eq, got.compare(string(w.buffered(), .{})));
}

test "fitting a text in a field" {
    try expectFit("ab   ", 5, "ab", 5, .{});
    try expectFit("   ab", 5, "ab", 5, .{ .pad = .before });
    try expectFit(" ab  ", 5, "ab", 5, .{ .pad = .around });
    try expectFit("ab", 2, "ab", 5, .{ .pad = .none });
    try expectFit("abcde", 5, "abcde", 5, .{ .mark = "\u{2026}" });
    try expectFit("abcd\u{2026}", 5, "abcdef", 5, .{ .mark = "\u{2026}" });
    try expectFit("\u{2026}cdef", 5, "abcdef", 5, .{ .mark = "\u{2026}", .cut = .start });
    try expectFit("abcde", 5, "abcdef", 5, .{});
    // The column a wide character leaves at the cut is filled, or not taken.
    try expectFit("\u{65e5}\u{2026} ", 4, "\u{65e5}\u{672c}\u{8a9e}", 4, .{ .mark = "\u{2026}" });
    try expectFit(" \u{2026}\u{8a9e}", 4, "\u{65e5}\u{672c}\u{8a9e}", 4, .{ .mark = "\u{2026}", .cut = .start, .pad = .before });
    try expectFit("\u{65e5}\u{2026}", 3, "\u{65e5}\u{672c}\u{8a9e}", 4, .{ .mark = "\u{2026}", .pad = .none });
    // A mark wider than the field is left out.
    try expectFit("ab", 2, "abcdef", 2, .{ .mark = "..." });
    try expectFit("...", 3, "abcdef", 3, .{ .mark = "..." });
    try expectFit("", 0, "abcdef", 0, .{ .mark = "\u{2026}" });
    try expectFit("   ", 3, "", 3, .{});
}

test "a field the writer has no room for is the writer's error" {
    var buffer: [4]u8 = undefined;
    for (0..buffer.len + 1) |len| {
        var w: std.Io.Writer = .fixed(buffer[0..len]);
        try std.testing.expectError(error.WriteFailed, fit(&w, "abc", .fromRaw(5), .{ .pad = .around }, .{}));
    }
}
