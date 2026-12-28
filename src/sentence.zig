//! Sentence boundaries (UAX #29, section 5): the default rules SB1 to
//! SB998 of Unicode 18.0.0, with no tailoring.
//!
//! SB8 looks ahead past a full stop for a lowercase letter, as far as the
//! first letter, separator or terminator. The answer holds for every
//! position up to where it stopped, so it is computed once per stop and a
//! pass stays linear in the text.
//!
//! Backward (`boundaryBefore`, `Iterator.prev`), a sentence can only end after
//! a paragraph separator or where the run after a terminator ends, so the
//! text is read back to one of the two and the same rules go forward from it
//! through that run. Nothing allocates.
const std = @import("std");
const aegis = @import("aegis");
const records = @import("records.zig");
const properties = @import("properties.zig");
const utf8 = @import("utf8.zig");
const grapheme = @import("grapheme.zig");

const SentenceBreak = properties.SentenceBreak;
pub const Span = grapheme.Span;
pub const Bytes = @import("domains.zig").Bytes;

/// The sentences of a string, in order.
pub const Iterator = struct {
    bytes: []const u8,
    /// Private: where the next segment starts; `offset` reads it.
    at: usize = 0,

    pub fn init(bytes: []const u8) Iterator {
        return .{ .bytes = bytes };
    }

    /// An iterator whose next sentence starts at `at`, a boundary of `bytes`:
    /// its start, its end, or where an earlier sentence started or ended.
    /// `boundaryBefore` finds one from any offset.
    pub fn initAt(bytes: []const u8, at: Bytes) Iterator {
        aegis.assert.invariant(at.compare(.fromRaw(bytes.len)) != .gt, "the offset is within the text");
        return .{ .bytes = bytes, .at = at.raw() };
    }

    /// Where the next segment starts.
    pub fn offset(it: *const Iterator) Bytes {
        return .fromRaw(it.at);
    }

    /// The next sentence, or null at the end.
    pub fn next(it: *Iterator) ?[]const u8 {
        const s = it.nextSpan() orelse return null;
        return s.of(it.bytes);
    }

    /// The next sentence's byte range, or null at the end.
    pub fn nextSpan(it: *Iterator) ?Span {
        if (it.at >= it.bytes.len) return null;
        const start = it.at;
        it.at = endOf(it.bytes, start);
        return .{ .start = .fromRaw(start), .end = .fromRaw(it.at) };
    }

    /// The sentence before `offset()`, or null at the start; `offset()` moves
    /// back to where it starts, so `next` gives it again.
    pub fn prev(it: *Iterator) ?[]const u8 {
        const s = it.prevSpan() orelse return null;
        return s.of(it.bytes);
    }

    /// The byte range of the sentence before `offset()`, or null at the
    /// start. Stepping back over a whole text is linear in it.
    pub fn prevSpan(it: *Iterator) ?Span {
        const end = it.at;
        if (end == 0) return null;
        it.at = startOf(it.bytes, end);
        return .{ .start = .fromRaw(it.at), .end = .fromRaw(end) };
    }
};

/// The sentences of `bytes` by UAX #29's default rules.
pub fn iterate(bytes: []const u8) Iterator {
    return .init(bytes);
}

const Next = struct { class: SentenceBreak, len: u3 };

const ascii: [128]SentenceBreak = blk: {
    @setEvalBranchQuota(100_000);
    var classes: [128]SentenceBreak = undefined;
    for (&classes, 0..) |*c, cp| c.* = properties.sentenceBreak(cp);
    break :blk classes;
};

inline fn classAt(bytes: []const u8, at: usize) Next {
    const lead = bytes[at];
    if (lead < 0x80) return .{ .class = ascii[lead], .len = 1 };
    const d = utf8.decode(bytes[at..]);
    return .{ .class = properties.sentenceBreak(d.code_point), .len = d.len };
}

fn paraSep(c: SentenceBreak) bool {
    return c == .sep or c == .cr or c == .lf;
}

fn saTerm(c: SentenceBreak) bool {
    return c == .s_term or c == .a_term;
}

/// Where a terminator's run stands: SATerm Close*, then Sp*, then a ParaSep.
const Run = enum { none, close, space, separator };

/// What the rules read behind a position, carried forward a code point at a
/// time.
const Behind = struct {
    /// The class of the code point just behind, as written.
    raw: SentenceBreak,
    /// The last two classes SB5 kept, the last first; null before the text.
    last: SentenceBreak,
    before: ?SentenceBreak = null,
    run: Run,
    /// The run's terminator is an ATerm (SB8).
    full_stop: bool,
    /// SB8's lookahead: the answer, and where the search for it stopped.
    lower: bool = false,
    lower_until: usize = 0,

    fn of(first: SentenceBreak) Behind {
        return .{ .raw = first, .last = first, .run = if (saTerm(first)) .close else .none, .full_stop = first == .a_term };
    }

    /// Whether the position before the code point at `at`, of class `c`, is a
    /// boundary.
    fn isBoundary(b: *Behind, bytes: []const u8, at: usize, c: SentenceBreak) bool {
        if (b.raw == .cr and c == .lf) return false; // SB3
        if (paraSep(b.raw)) return true; // SB4
        if (c == .extend or c == .format) return false; // SB5
        if (b.last == .a_term and c == .numeric) return false; // SB6
        if (b.before) |x| if ((x == .upper or x == .lower) and b.last == .a_term and c == .upper) return false; // SB7
        const ended = b.run == .close or b.run == .space;
        if (ended and b.full_stop and lowerFollows(bytes, at, &b.lower_until, &b.lower)) return false; // SB8
        if (ended and (c == .s_continue or saTerm(c))) return false; // SB8a
        if (b.run == .close and (c == .close or c == .sp or paraSep(c))) return false; // SB9
        if (ended and (c == .sp or paraSep(c))) return false; // SB10
        return b.run != .none; // SB11, SB998
    }

    /// Takes in a code point of class `c`.
    fn push(b: *Behind, c: SentenceBreak) void {
        b.raw = c;
        if (c == .extend or c == .format) return; // SB5
        if (saTerm(c)) {
            b.run = .close;
            b.full_stop = c == .a_term;
        } else b.run = switch (b.run) {
            .close => if (c == .close) .close else if (c == .sp) .space else if (paraSep(c)) .separator else .none,
            .space => if (c == .sp) .space else if (paraSep(c)) .separator else .none,
            .none, .separator => .none,
        };
        b.before = b.last;
        b.last = c;
    }
};

/// The end of the sentence that starts at `start`, which must be a boundary
/// (the start of the text, or the end of an earlier sentence); `start` itself
/// at the end of the text, where no sentence starts.
pub fn boundaryAfter(bytes: []const u8, start: Bytes) Bytes {
    if (start.eql(.fromRaw(bytes.len))) return start;
    return .fromRaw(endOf(bytes, start.raw()));
}

/// The last boundary before `offset` (0 < `offset` <= `bytes.len`): where the
/// sentence that holds byte `offset - 1` starts, as segmenting `bytes` from
/// its start finds it. The text is read back no further than the terminator
/// or separator that ended the sentence before.
pub fn boundaryBefore(bytes: []const u8, offset: Bytes) Bytes {
    aegis.assert.invariant(offset.compare(.fromRaw(0)) == .gt and offset.compare(.fromRaw(bytes.len)) != .gt, "a boundary before the offset exists");
    return .fromRaw(startOf(bytes, offset.raw()));
}

/// The sentence that holds the byte at `offset`, any offset. Null at the end
/// of the text and past it, where there is no byte.
pub fn spanAt(bytes: []const u8, offset: Bytes) ?Span {
    if (offset.compare(.fromRaw(bytes.len)) != .lt) return null;
    const after = offset.add(.fromRaw(1)) catch aegis.assert.never("an offset inside the text has one after it");
    const start = startOf(bytes, after.raw());
    return .{ .start = .fromRaw(start), .end = .fromRaw(endOf(bytes, start)) };
}

fn endOf(bytes: []const u8, start: usize) usize {
    const first = classAt(bytes, start);
    var at = start + first.len;
    var behind: Behind = .of(first.class);
    while (at < bytes.len) {
        const n = classAt(bytes, at);
        if (behind.isBoundary(bytes, at, n.class)) return at;
        behind.push(n.class);
        at += n.len;
    }
    return bytes.len;
}

/// A code point read backward: its class, and where it starts and ends.
const Back = struct { class: SentenceBreak, start: usize, end: usize };

/// The code point that holds byte `end - 1` (0 < `end`), as decoding from the
/// start of the text finds it.
fn readBefore(bytes: []const u8, end: usize) Back {
    const start = if (bytes[end - 1] < 0x80) end - 1 else records.codePointStart(bytes, end);
    const n = classAt(bytes, start);
    return .{ .class = n.class, .start = start, .end = start + n.len };
}

/// The last class before `end` that SB5 keeps, or null where there is none.
/// SB7 asks it for a letter, which stands in the sentence of the terminator
/// after it: marks at a sentence's start lead back to a separator or nothing.
fn keptBefore(bytes: []const u8, end: usize) ?SentenceBreak {
    var at = end;
    while (at > 0) {
        const c = readBefore(bytes, at);
        if (c.class != .extend and c.class != .format) return c.class;
        at = c.start;
    }
    return null;
}

/// The last boundary before `end` (0 < `end` <= `bytes.len`). Only two places
/// can be one: after a separator (SB4), and where the run after a terminator
/// ends (SB11). The nearest of either is looked for back from `end`, so what a
/// terminator's run is read through lies after every one still to be found.
fn startOf(bytes: []const u8, end: usize) usize {
    var at = end;
    while (at > 0) {
        const c = readBefore(bytes, at);
        at = c.start;
        if (paraSep(c.class)) {
            const split = c.class == .cr and c.end < bytes.len and bytes[c.end] == '\n';
            if (c.end < end and !split) return c.end;
        } else if (saTerm(c.class)) {
            if (runEnd(bytes, c, end)) |boundary| return boundary;
        }
    }
    return 0;
}

/// Where the run after the terminator `term` ends in a boundary before `end`,
/// if it does.
fn runEnd(bytes: []const u8, term: Back, end: usize) ?usize {
    var behind: Behind = .of(term.class);
    behind.before = keptBefore(bytes, term.start);
    var at = term.end;
    while (at < end) {
        const n = classAt(bytes, at);
        if (behind.isBoundary(bytes, at, n.class)) return at;
        // Another terminator, or a separator, was looked at before this one.
        if (saTerm(n.class) or paraSep(n.class)) return null;
        behind.push(n.class);
        if (behind.run == .none) return null;
        at += n.len;
    }
    return null;
}

/// SB8: whether, from `at`, a Lower comes before any OLetter, Upper, ParaSep
/// or SATerm. `until` and `answer` keep the last search: it holds for any
/// position before where it stopped.
fn lowerFollows(bytes: []const u8, at: usize, until: *usize, answer: *bool) bool {
    if (at < until.*) return answer.*;
    var i = at;
    while (i < bytes.len) {
        const n = classAt(bytes, i);
        switch (n.class) {
            .lower => {
                until.* = i;
                answer.* = true;
                return true;
            },
            .o_letter, .upper, .sep, .cr, .lf, .s_term, .a_term => {
                until.* = i;
                answer.* = false;
                return false;
            },
            else => i += n.len,
        }
    }
    until.* = bytes.len;
    answer.* = false;
    return false;
}

test "sentences" {
    var it = iterate("He said, \u{201c}Are you going?\u{201d} John shook his head. etc. ok.\n\nThe end.");
    const want = [_][]const u8{ "He said, \u{201c}Are you going?\u{201d} ", "John shook his head. etc. ok.\n", "\n", "The end." };
    for (want) |w| try std.testing.expectEqualStrings(w, it.next().?);
    try std.testing.expectEqual(null, it.next());
}

test "the boundary after the end of a text is its end" {
    try std.testing.expectEqual(0, boundaryAfter("", .fromRaw(0)).raw());
    try std.testing.expectEqual(3, boundaryAfter("Hi.", .fromRaw(0)).raw());
    try std.testing.expectEqual(3, boundaryAfter("Hi.", .fromRaw(3)).raw());
}

test "sentences backward, and the sentence that holds a byte" {
    const text = "Mr. Smith left at 3.14. \u{201c}Why?\u{201d} he said.\u{301}) \r\n\u{301}Go! ... Etc. And";
    const want = [_][]const u8{ "Mr. ", "Smith left at 3.14. ", "\u{201c}Why?\u{201d} ", "he said.\u{301}) \r\n", "\u{301}Go! ... ", "Etc. ", "And" };
    var forward = iterate(text);
    for (want) |w| try std.testing.expectEqualStrings(w, forward.next().?);
    var it: Iterator = .initAt(text, .fromRaw(text.len));
    var k = want.len;
    while (k > 0) {
        k -= 1;
        try std.testing.expectEqualStrings(want[k], it.prev().?);
    }
    try std.testing.expectEqual(null, it.prev());
    try std.testing.expectEqualStrings(want[0], it.next().?);
    try std.testing.expectEqual(4, boundaryBefore(text, .fromRaw(20)).raw());
    try std.testing.expectEqualStrings(want[1], spanAt(text, .fromRaw(20)).?.of(text));
    try std.testing.expectEqual(null, spanAt(text, .fromRaw(text.len)));
    try std.testing.expectEqual(null, spanAt("", .fromRaw(0)));
}
