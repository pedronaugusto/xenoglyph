//! Word boundaries (UAX #29, section 4): the default rules WB1 to WB999 of
//! Unicode 18.0.0, with no tailoring. A segment is a word, a run of
//! horizontal space, or a single other character (punctuation, a symbol, a
//! line break); `isWordLike` tells a word from the rest.
//!
//! Every rule reads at most one code point past the boundary it decides,
//! skipping the Extend, Format and ZWJ code points WB4 ignores, and a
//! segment's own text: each code point is read at most twice, so a pass is
//! linear in the text. Backward (`boundaryBefore`, `Iterator.prev`) the same
//! rules read the text before a position instead, as far back as the class
//! before last and the start of a run of regional indicators. Nothing
//! allocates.
const std = @import("std");
const aegis = @import("aegis");
const records = @import("records.zig");
const properties = @import("properties.zig");
const utf8 = @import("utf8.zig");
const grapheme = @import("grapheme.zig");

const WordBreak = properties.WordBreak;
pub const Span = grapheme.Span;
pub const Bytes = @import("domains.zig").Bytes;

/// The words and the runs between them of a string, in order.
pub const Iterator = struct {
    bytes: []const u8,
    /// Private: where the next segment starts; `offset` reads it.
    at: usize = 0,

    pub fn init(bytes: []const u8) Iterator {
        return .{ .bytes = bytes };
    }

    /// An iterator whose next segment starts at `at`, a boundary of `bytes`:
    /// its start, its end, or where an earlier segment started or ended.
    /// `boundaryBefore` finds one from any offset.
    pub fn initAt(bytes: []const u8, at: Bytes) Iterator {
        aegis.assert.invariant(at.compare(.fromRaw(bytes.len)) != .gt, "the offset is within the text");
        return .{ .bytes = bytes, .at = at.raw() };
    }

    /// Where the next segment starts.
    pub fn offset(it: *const Iterator) Bytes {
        return .fromRaw(it.at);
    }

    /// The next segment, or null at the end.
    pub fn next(it: *Iterator) ?[]const u8 {
        const s = it.nextSpan() orelse return null;
        return s.of(it.bytes);
    }

    /// The next segment's byte range, or null at the end.
    pub fn nextSpan(it: *Iterator) ?Span {
        if (it.at >= it.bytes.len) return null;
        const start = it.at;
        it.at = endOf(it.bytes, start);
        return .{ .start = .fromRaw(start), .end = .fromRaw(it.at) };
    }

    /// The segment before `offset()`, or null at the start; `offset()` moves
    /// back to where it starts, so `next` gives it again.
    pub fn prev(it: *Iterator) ?[]const u8 {
        const s = it.prevSpan() orelse return null;
        return s.of(it.bytes);
    }

    /// The byte range of the segment before `offset()`, or null at the start.
    /// Stepping back over a whole text is linear in it: a run of regional
    /// indicators is counted once however many segments it holds.
    pub fn prevSpan(it: *Iterator) ?Span {
        const end = it.at;
        if (end == 0) return null;
        it.at = startOf(it.bytes, end, true);
        return .{ .start = .fromRaw(it.at), .end = .fromRaw(end) };
    }
};

/// The words of `bytes` by UAX #29's default rules.
pub fn iterate(bytes: []const u8) Iterator {
    return .init(bytes);
}

/// Whether a segment is a word: it holds a letter (an ideograph or a kana
/// included), a digit, or a connector such as `_`. A run of space, a
/// punctuation mark, a symbol or an emoji is not.
pub fn isWordLike(segment: []const u8) bool {
    var it: utf8.Iterator = .init(segment);
    while (it.next()) |cp| switch (properties.wordBreak(cp)) {
        .a_letter, .hebrew_letter, .numeric, .katakana, .extend_num_let => return true,
        else => if (properties.generalCategory(cp).isLetter()) return true,
    };
    return false;
}

/// The last boundary before `offset` (0 < `offset` <= `bytes.len`): where the
/// segment that holds byte `offset - 1` starts, as segmenting `bytes` from its
/// start finds it. The text before is read only as far as the rules need.
pub fn boundaryBefore(bytes: []const u8, offset: Bytes) Bytes {
    aegis.assert.invariant(offset.compare(.fromRaw(0)) == .gt and offset.compare(.fromRaw(bytes.len)) != .gt, "a boundary before the offset exists");
    return .fromRaw(startOf(bytes, offset.raw(), false));
}

/// The segment that holds the byte at `offset`, any offset: the word under a
/// pointer. Null at the end of the text and past it, where there is no byte.
pub fn spanAt(bytes: []const u8, offset: Bytes) ?Span {
    if (offset.compare(.fromRaw(bytes.len)) != .lt) return null;
    const after = offset.add(.fromRaw(1)) catch aegis.assert.never("an offset inside the text has one after it");
    const start = startOf(bytes, after.raw(), false);
    return .{ .start = .fromRaw(start), .end = .fromRaw(endOf(bytes, start)) };
}

const Next = struct { class: WordBreak, code_point: u21, len: u3 };

const ascii: [128]WordBreak = blk: {
    @setEvalBranchQuota(100_000);
    var classes: [128]WordBreak = undefined;
    for (&classes, 0..) |*c, cp| c.* = properties.wordBreak(cp);
    break :blk classes;
};

inline fn classAt(bytes: []const u8, at: usize) Next {
    const lead = bytes[at];
    if (lead < 0x80) return .{ .class = ascii[lead], .code_point = lead, .len = 1 };
    const d = utf8.decode(bytes[at..]);
    return .{ .class = properties.wordBreak(d.code_point), .code_point = d.code_point, .len = d.len };
}

fn ignored(c: WordBreak) bool {
    return c == .extend or c == .format or c == .zwj;
}

fn ahLetter(c: WordBreak) bool {
    return c == .a_letter or c == .hebrew_letter;
}

fn midNumLetQ(c: WordBreak) bool {
    return c == .mid_num_let or c == .single_quote;
}

/// The first class at or after `at` that WB4 does not ignore, or null at
/// the end of the text.
fn effectiveFrom(bytes: []const u8, at: usize) ?WordBreak {
    var i = at;
    while (i < bytes.len) {
        const n = classAt(bytes, i);
        if (!ignored(n.class)) return n.class;
        i += n.len;
    }
    return null;
}

/// The end of the segment that starts at `start`, which must be a boundary
/// (the start of the text, or the end of an earlier segment); `start` itself
/// at the end of the text, where no segment starts.
pub fn boundaryAfter(bytes: []const u8, start: Bytes) Bytes {
    if (start.eql(.fromRaw(bytes.len))) return start;
    return .fromRaw(endOf(bytes, start.raw()));
}

fn endOf(bytes: []const u8, start: usize) usize {
    const first = classAt(bytes, start);
    var at = start + first.len;
    // The class of the code point before `at`, as written.
    var raw = first.class;
    // The last two classes WB4 kept, the last first; null before the text.
    var last: WordBreak = first.class;
    var before: ?WordBreak = null;
    // The run of regional indicators ending at `last` is odd.
    var ri_odd = first.class == .regional_indicator;
    while (at < bytes.len) {
        const n = classAt(bytes, at);
        const c = n.class;
        switch (beside(raw, c, n.code_point)) {
            .join => {},
            .boundary => return at,
            .depends => switch (pairs[@backingInt(last)][@backingInt(c)]) {
                .join => {},
                .boundary => return at,
                .depends => if (!joins(Ahead{ .bytes = bytes, .at = at + n.len }, before, last, c, ri_odd)) return at,
            },
        }
        raw = c;
        if (!ignored(c)) {
            ri_odd = c == .regional_indicator and !(last == .regional_indicator and ri_odd);
            before = last;
            last = c;
        }
        at += n.len;
    }
    return bytes.len;
}

/// WB3 to WB4, which read the two code points beside a position as written:
/// `raw`, then `cp` of class `c`. `.depends` where the rules after them
/// decide, on the classes WB4 keeps.
inline fn beside(raw: WordBreak, c: WordBreak, cp: u21) Decision {
    if (raw == .cr and c == .lf) return .join; // WB3
    if (hard(raw) or hard(c)) return .boundary; // WB3a, WB3b
    if (raw == .zwj and properties.emoji(cp).extended_pictographic) return .join; // WB3c
    if (raw == .w_seg_space and c == .w_seg_space) return .join; // WB3d
    if (ignored(c)) return .join; // WB4
    return .depends;
}

fn hard(c: WordBreak) bool {
    return c == .newline or c == .cr or c == .lf;
}

/// A code point read backward: its class, itself, and where it starts and
/// ends.
const Back = struct { class: WordBreak, code_point: u21, start: usize, end: usize };

/// The code point that holds byte `end - 1` (0 < `end`), as decoding from the
/// start of the text finds it.
fn readBefore(bytes: []const u8, end: usize) Back {
    const start = if (bytes[end - 1] < 0x80) end - 1 else records.codePointStart(bytes, end);
    const n = classAt(bytes, start);
    return .{ .class = n.class, .code_point = n.code_point, .start = start, .end = start + n.len };
}

/// The code point before `end` (0 < `end`) that the rules after WB4 read: the
/// last it does not ignore, or, where what it ignores starts the text or
/// follows a line break, the first of those, which stands for itself.
fn keptBefore(bytes: []const u8, end: usize) Back {
    var c = readBefore(bytes, end);
    while (ignored(c.class) and c.start > 0) {
        const p = readBefore(bytes, c.start);
        if (hard(p.class)) break;
        c = p;
    }
    return c;
}

/// Whether the run of regional indicators that ends with `last` is odd.
fn regionalRunOdd(bytes: []const u8, last: Back) bool {
    var odd = true;
    var at = last.start;
    while (at > 0) {
        const b = keptBefore(bytes, at);
        if (b.class != .regional_indicator) break;
        odd = !odd;
        at = b.start;
    }
    return odd;
}

/// Whether the position between `p` and the code point `c` after it is a
/// boundary: what `endOf` decides there, its context read back from the text.
/// That context starts with the segment, and this one can hold what lies
/// before it, which changes nothing: a rule that reads the class before last
/// (WB7, WB7c, WB11) has one that joins that class to the last (WB6, WB7b,
/// WB12), so where one applies the segment holds both.
fn isBoundary(bytes: []const u8, p: Back, c: Back) bool {
    switch (beside(p.class, c.class, c.code_point)) {
        .join => return false,
        .boundary => return true,
        .depends => {},
    }
    const last = keptBefore(bytes, c.start);
    switch (pairs[@backingInt(last.class)][@backingInt(c.class)]) {
        .join => return false,
        .boundary => return true,
        .depends => {},
    }
    const before: ?WordBreak = if (last.start == 0) null else keptBefore(bytes, last.start).class;
    const ri_odd = c.class == .regional_indicator and last.class == .regional_indicator and regionalRunOdd(bytes, last);
    return !joins(Ahead{ .bytes = bytes, .at = c.end }, before, last.class, c.class, ri_odd);
}

/// The last boundary before `end` (0 < `end` <= `bytes.len`). With
/// `at_boundary`, `end` is a boundary itself, which decides a run of regional
/// indicators it falls in without counting the run.
fn startOf(bytes: []const u8, end: usize, comptime at_boundary: bool) usize {
    if (at_boundary and end < bytes.len and classAt(bytes, end).class == .regional_indicator) {
        // A boundary between two regional indicators: the run before it is
        // even, so the last two are a segment.
        const second = keptBefore(bytes, end);
        if (second.class == .regional_indicator and second.start > 0) {
            const first = keptBefore(bytes, second.start);
            if (first.class == .regional_indicator) return first.start;
        }
    }
    var c = readBefore(bytes, end);
    while (c.start > 0) {
        const p = readBefore(bytes, c.start);
        if (isBoundary(bytes, p, c)) return c.start;
        c = p;
    }
    return 0;
}

/// The code point after the one decided, past what WB4 ignores, read only
/// when a rule asks for it.
const Ahead = struct {
    bytes: []const u8,
    at: usize,

    fn get(a: Ahead) ?WordBreak {
        return effectiveFrom(a.bytes, a.at);
    }
};

const Decision = enum { boundary, join, depends };

/// For each pair of classes (the last kept, the next), the rules' answer
/// when no wider context can change it, and `.depends` when the class
/// before, the class after or a run of regional indicators can: a row for
/// each last class and a letter for each next, in `WordBreak`'s order, `j`
/// a join, `b` a boundary, `d` depends. Written out: built by asking `joins`
/// every context at compile time, it took seconds of every compile that
/// breaks words. The test "the pairs table is what joins answers in every
/// context a rule reads" asks it again, and names any entry that differs.
const pairs: [count][count]Decision = decoded(.{
    "bbbbbbbbbbbbbbbbbbb", // other
    "bbbbbbbbbbbbbbbbbbb", // cr
    "bbbbbbbbbbbbbbbbbbb", // lf
    "bbbbbbbbbbbbbbbbbbb", // newline
    "bbbbbbbbbbbbbbbbbbb", // extend
    "bbbbbbbbbbbbbbbbbbb", // zwj
    "bbbbbbdbbbbbbbbbbbb", // regional_indicator
    "bbbbbbbbbbbbbbbbbbb", // format
    "bbbbbbbbjbbbbbbbbjb", // katakana
    "bbbbbbbbbjjjdddbjjb", // hebrew_letter
    "bbbbbbbbbjjdbddbjjb", // a_letter
    "bbbbbbbbbddbbbbbdbb", // single_quote
    "bbbbbbbbbdbbbbbbbbb", // double_quote
    "bbbbbbbbbddbbbbbdbb", // mid_num_let
    "bbbbbbbbbddbbbbbbbb", // mid_letter
    "bbbbbbbbbbbbbbbbdbb", // mid_num
    "bbbbbbbbbjjdbdbdjjb", // numeric
    "bbbbbbbbjjjbbbbbjjb", // extend_num_let
    "bbbbbbbbbbbbbbbbbbb", // w_seg_space
});

fn decoded(comptime rows: [count]*const [count]u8) [count][count]Decision {
    var table: [count][count]Decision = undefined;
    for (rows, &table) |row, *out| for (row, out) |letter, *d| {
        d.* = switch (letter) {
            'j' => .join,
            'b' => .boundary,
            'd' => .depends,
            else => @compileError("a pair is j, b or d"),
        };
    };
    return table;
}

/// What `pairs` holds for `last` then `c`: `joins` asked every context a
/// rule reads, a class no rule names in those places answering as Other does.
fn pairFrom(last: WordBreak, c: WordBreak) Decision {
    const named = [_]?WordBreak{ null, .other, .a_letter, .hebrew_letter, .numeric, .katakana, .extend_num_let, .single_quote, .double_quote, .mid_letter, .mid_num, .mid_num_let, .regional_indicator };
    const Fixed = struct {
        value: ?WordBreak,
        fn get(f: @This()) ?WordBreak {
            return f.value;
        }
    };
    const first = joins(Fixed{ .value = null }, null, last, c, false);
    for (named) |b| for (named) |a| for ([_]bool{ false, true }) |odd| {
        if (joins(Fixed{ .value = a }, b, last, c, odd) != first) return .depends;
    };
    return if (first) .join else .boundary;
}

const count = @typeInfo(WordBreak).@"enum".field_names.len;

/// WB5 to WB16: whether `c` joins the word that ends `last` (preceded by
/// `before`). `ahead.get()` is the class after `c`.
fn joins(ahead: anytype, before: ?WordBreak, last: WordBreak, c: WordBreak, ri_odd: bool) bool {
    if (ahLetter(last) and ahLetter(c)) return true; // WB5
    if (ahLetter(last) and (c == .mid_letter or midNumLetQ(c))) { // WB6
        if (ahead.get()) |next| if (ahLetter(next)) return true;
    }
    if (before) |b| if (ahLetter(b) and (last == .mid_letter or midNumLetQ(last)) and ahLetter(c)) return true; // WB7
    if (last == .hebrew_letter and c == .single_quote) return true; // WB7a
    if (last == .hebrew_letter and c == .double_quote) { // WB7b
        if (ahead.get()) |next| if (next == .hebrew_letter) return true;
    }
    if (before) |b| if (b == .hebrew_letter and last == .double_quote and c == .hebrew_letter) return true; // WB7c
    if (last == .numeric and c == .numeric) return true; // WB8
    if (ahLetter(last) and c == .numeric) return true; // WB9
    if (last == .numeric and ahLetter(c)) return true; // WB10
    if (before) |b| if (b == .numeric and (last == .mid_num or midNumLetQ(last)) and c == .numeric) return true; // WB11
    if (last == .numeric and (c == .mid_num or midNumLetQ(c))) { // WB12
        if (ahead.get()) |next| if (next == .numeric) return true;
    }
    if (last == .katakana and c == .katakana) return true; // WB13
    if ((ahLetter(last) or last == .numeric or last == .katakana or last == .extend_num_let) and c == .extend_num_let) return true; // WB13a
    if (last == .extend_num_let and (ahLetter(c) or c == .numeric or c == .katakana)) return true; // WB13b
    if (last == .regional_indicator and c == .regional_indicator and ri_odd) return true; // WB15, WB16
    return false; // WB999
}

test "words of a sentence" {
    var it = iterate("The quick (\u{201c}brown\u{201d}) fox can\u{2019}t jump 32.3 feet, right?");
    const want = [_][]const u8{ "The", " ", "quick", " ", "(", "\u{201c}", "brown", "\u{201d}", ")", " ", "fox", " ", "can\u{2019}t", " ", "jump", " ", "32.3", " ", "feet", ",", " ", "right", "?" };
    for (want) |w| try std.testing.expectEqualStrings(w, it.next().?);
    try std.testing.expectEqual(null, it.next());
}

test "the boundary after the end of a text is its end" {
    try std.testing.expectEqual(0, boundaryAfter("", .fromRaw(0)).raw());
    try std.testing.expectEqual(3, boundaryAfter("abc", .fromRaw(0)).raw());
    try std.testing.expectEqual(3, boundaryAfter("abc", .fromRaw(3)).raw());
}

test "the pairs table is what joins answers in every context a rule reads" {
    var differ: usize = 0;
    for (0..count) |l| for (0..count) |r| {
        const last: WordBreak = @fromBackingInt(@intCast(l));
        const c: WordBreak = @fromBackingInt(@intCast(r));
        const want = pairFrom(last, c);
        if (pairs[l][r] != want) {
            std.debug.print("pairs: {t} then {t} is .{t}, joins says .{t}\n", .{ last, c, pairs[l][r], want });
            differ += 1;
        }
    };
    try std.testing.expectEqual(0, differ);
}

test "words backward, and the word that holds a byte" {
    const text = "can\u{2019}t  3.14\u{301}: \u{1f1e8}\u{1f1ed}\u{1f1e8}\r\n\u{301}\"\u{5d0}\"\u{5d0}";
    const want = [_][]const u8{ "can\u{2019}t", "  ", "3.14\u{301}", ":", " ", "\u{1f1e8}\u{1f1ed}", "\u{1f1e8}", "\r\n", "\u{301}", "\"", "\u{5d0}\"\u{5d0}" };
    var it: Iterator = .initAt(text, .fromRaw(text.len));
    var k = want.len;
    while (k > 0) {
        k -= 1;
        try std.testing.expectEqualStrings(want[k], it.prev().?);
    }
    try std.testing.expectEqual(null, it.prev());
    try std.testing.expectEqualStrings(want[0], it.next().?);
    // From inside a word, and inside a character of it.
    try std.testing.expectEqual(0, boundaryBefore(text, .fromRaw(5)).raw());
    try std.testing.expectEqualStrings("can\u{2019}t", spanAt(text, .fromRaw(4)).?.of(text));
    try std.testing.expectEqualStrings("  ", spanAt(text, .fromRaw(7)).?.of(text));
    try std.testing.expectEqual(null, spanAt(text, .fromRaw(text.len)));
    try std.testing.expectEqual(null, spanAt(text, .fromRaw(std.math.maxInt(usize))));
}
