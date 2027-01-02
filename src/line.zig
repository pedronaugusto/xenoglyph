//! Line break opportunities (UAX #14): the default rules LB1 to LB31 of
//! Unicode 18.0.0, and the tailorings CSS names `line-break` and `word-break`,
//! as `Options`. A segment ends where a line may break, and `Break.mandatory`
//! says where it must: after a hard line break.
//!
//! The rules read context on both sides of a position. Behind it, what they
//! read reduces to a few values carried forward (the last two items, the
//! last that is not a space and the one before it, a number in progress,
//! the parity of a run of regional indicators); ahead, at most two items,
//! read only when a rule asks. So one pass is linear in the text, and the
//! iterator carries its context from one segment to the next: some rules
//! (LB15a, LB19a, LB20a, LB21a) read the item before a break. Nothing
//! allocates.
const std = @import("std");
const aegis = @import("aegis");
const classes = @import("classes.zig");
const records = @import("records.zig");
const utf8 = @import("utf8.zig");
const grapheme = @import("grapheme.zig");
const domains = @import("domains.zig");
const properties = @import("properties.zig");

const Class = classes.LineBreak;
const Line = classes.Line;
pub const Span = grapheme.Span;

/// Where lines break beyond UAX #14's default rules, which the default values
/// are: `line-break` and `word-break` of CSS Text 3 ("Line Breaking
/// Strictness", §5.2, and "Breaking Rules for Letters", §5.1, of the Candidate
/// Recommendation Draft of 14 August 2026). What the options do not ask for is
/// not compiled in.
pub const Options = struct {
    /// What may begin a line of Chinese or Japanese.
    strictness: Strictness = .strict,
    /// Where a break may come within a word.
    words: Words = .normal,
    /// The text is Chinese or Japanese, where CSS lets `.normal` and `.loose`
    /// break before more characters. The text's language says so, not its
    /// characters.
    chinese_or_japanese: bool = false,

    pub const Strictness = enum {
        /// No line begins with a small kana, a prolonged sound mark or any
        /// other nonstarter: the default rules.
        strict,
        /// In Chinese or Japanese a line may begin with U+301C WAVE DASH and
        /// U+30A0 KATAKANA-HIRAGANA DOUBLE HYPHEN; in other text this is
        /// `.strict`. A line does not begin with a small kana: CSS moved those
        /// to `loose` in 2026, where UAX #14 and older CSS had them here.
        normal,
        /// As `.normal`, for short lines. Small kana and the prolonged sound
        /// mark (Line_Break CJ) are as other kana. A line may also begin with
        /// an iteration mark (々, 〻, ゝ, ゞ, ヽ, ヾ), with U+2010 HYPHEN or
        /// U+2013 EN DASH after an ideograph, and break between two leaders
        /// or ellipses. In Chinese or Japanese it may also begin with a
        /// centered mark (・ ： ； ･ ‼ ⁇ ⁈ ⁉ ！ ？) or a wide suffix (％),
        /// and end with a wide prefix (￥).
        loose,
    };

    pub const Words = enum {
        /// By the default rules: between ideographs, not between letters.
        normal,
        /// Between any two letters or digits, as if they were ideographs, but
        /// for those of one grapheme cluster. `strictness` holds as before.
        break_all,
        /// Not between two letters, digits or ideographs, whatever
        /// `strictness` allows: as Korean is set, with breaks at spaces.
        keep_all,
    };
};

/// A line's byte range, and whether it must end there.
pub const Break = struct {
    span: Span,
    /// The segment ends with a hard line break (BK, CR, LF or NL, as LB4
    /// and LB5 have them), so the line must end.
    mandatory: bool,
};

/// One item of the text as the rules after LB9 see it: a code point with
/// the combining marks and joiners that attach to it.
const Item = Line;

/// LB10: a combining mark or joiner that attaches to nothing reads as
/// U+0041.
const letter_a: Item = .{ .class = .alphabetic };

fn hard(c: Class) bool {
    return c == .mandatory_break or c == .carriage_return or c == .line_feed or c == .next_line;
}

fn attaching(c: Class) bool {
    return c == .combining_mark or c == .zwj;
}

/// LB9: what a combining mark attaches to; not a hard break, a space or a
/// zero width space.
fn base(c: Class) bool {
    return !(hard(c) or c == .space or c == .zw_space);
}

fn letter(c: Class) bool {
    return c == .alphabetic or c == .hebrew_letter;
}

fn hangul(c: Class) bool {
    return switch (c) {
        .jl, .jv, .jt, .h2, .h3 => true,
        else => false,
    };
}

/// LB28a's (AK | ◌ | AS).
fn aksara(i: Item) bool {
    return i.class == .aksara or i.class == .aksara_start or i.dotted_circle;
}

/// What `Options` ask of a code point beyond its class.
const Traits = struct {
    /// A break may come before it where the rules for its class have none: it
    /// is read as an ideograph from there, after what `freed` says.
    freed: enum { never, always, after_ideograph, after_inseparable } = .never,
    /// A wide prefix a break may come after: read as an ideograph from there.
    ends_line: bool = false,
    /// A letter, digit or ideograph: `.keep_all` holds two of them together.
    in_word: bool = false,
};

/// What the rules read behind a position, carried forward item by item.
pub const Behind = struct {
    /// Before the first code point: no position has been decided.
    started: bool = false,
    /// The class of the code point just behind, as written (LB4 to LB8a).
    raw: Class = .alphabetic,
    /// The last two items, the last first; null is the start of the text.
    last: ?Item = null,
    before: ?Item = null,
    /// The last item that is not a space, and the one before it (LB8, LB14
    /// to LB17 read through spaces).
    solid: ?Item = null,
    before_solid: ?Item = null,
    /// LB25: NU (SY | IS)*, then (CL | CP).
    number: enum { none, digits, closed } = .none,
    /// The run of regional indicators ending at `last` is odd (LB30a).
    ri_odd: bool = false,
    /// What the options ask of `last`.
    ends_line: bool = false,
    in_word: bool = false,

    fn lastIs(b: Behind, c: Class) bool {
        return if (b.last) |l| l.class == c else false;
    }

    /// Takes in the code point `record` stands for.
    fn push(b: *Behind, record: Line, traits: Traits) void {
        defer b.started = true;
        defer b.raw = record.class;
        // LB9: a mark or joiner after a base joins it and changes nothing.
        if (attaching(record.class)) if (b.last) |l| if (base(l.class)) return;
        const item = if (attaching(record.class)) letter_a else record;
        b.ri_odd = item.class == .regional_indicator and !(b.lastIs(.regional_indicator) and b.ri_odd);
        b.number = switch (item.class) {
            .numeric => .digits,
            .break_symbols, .infix_numeric => if (b.number == .digits) .digits else .none,
            .close_punctuation, .close_parenthesis => if (b.number == .digits) .closed else .none,
            else => .none,
        };
        if (item.class != .space) {
            b.before_solid = b.last;
            b.solid = item;
        }
        b.before = b.last;
        b.last = item;
        b.ends_line = traits.ends_line;
        b.in_word = traits.in_word;
    }
};

/// The item that starts at `at` and the end of the marks attached to it, or
/// null at the end of the text: LB9 lookahead.
fn itemAt(bytes: []const u8, at: usize) ?struct { item: Item, end: usize } {
    if (at >= bytes.len) return null;
    const first = readLine(bytes[at..]);
    var end = at + first.len;
    var item = first.record;
    if (attaching(item.class)) item = letter_a else if (base(item.class)) {
        while (end < bytes.len) {
            const n = readLine(bytes[end..]);
            if (!attaching(n.record.class)) break;
            end += n.len;
        }
    }
    return .{ .item = item, .end = end };
}

const ascii: [128]Line = blk: {
    var lines: [128]Line = undefined;
    for (&lines, 0..) |*r, cp| r.* = records.line(cp);
    break :blk lines;
};

inline fn readLine(bytes: []const u8) struct { record: Line, len: u3 } {
    records.step();
    if (bytes[0] < 0x80) return .{ .record = ascii[bytes[0]], .len = 1 };
    const d = utf8.decode(bytes);
    return .{ .record = records.line(d.code_point), .len = d.len };
}

/// A code point as the options have the rules read it.
const Reading = struct { record: Line, len: u3, code_point: u21, traits: Traits = .{} };

inline fn read(comptime options: Options, bytes: []const u8) Reading {
    records.step();
    const d: utf8.Decoded = if (bytes[0] < 0x80) .{ .code_point = bytes[0], .len = 1 } else utf8.decode(bytes);
    var r: Reading = .{
        .record = if (d.code_point < 0x80) ascii[d.code_point] else records.line(d.code_point),
        .len = d.len,
        .code_point = d.code_point,
    };
    if (comptime loosens(options)) loosen(options, &r);
    switch (options.words) {
        .normal => {},
        .break_all => if (wordClass(r.record.class)) {
            r.record.class = .ideographic;
        },
        .keep_all => r.traits.in_word = r.record.class == .ideographic or wordClass(r.record.class) or
            (r.record.class == .nonstarter and nonstarterLetter(r.code_point)),
    }
    return r;
}

/// Whether `strictness` allows any break the default rules do not.
fn loosens(options: Options) bool {
    return switch (options.strictness) {
        .strict => false,
        .normal => options.chinese_or_japanese,
        .loose => true,
    };
}

/// What CSS Text 3 lists for `line-break: normal` and `loose` (§5.2).
fn loosen(comptime options: Options, r: *Reading) void {
    const cp = r.code_point;
    const loose = options.strictness == .loose;
    switch (r.record.class) {
        .nonstarter => switch (cp) {
            0x301c, 0x30a0 => if (options.chinese_or_japanese) {
                r.traits.freed = .always;
            },
            0x3005, 0x303b, 0x309d, 0x309e, 0x30fd, 0x30fe => if (loose) {
                r.traits.freed = .always;
            },
            0x30fb, 0xff1a, 0xff1b, 0xff65, 0x203c, 0x2047, 0x2048, 0x2049 => if (loose and options.chinese_or_japanese) {
                r.traits.freed = .always;
            },
            else => if (loose and properties.lineBreak(cp) == .conditional_japanese_starter) {
                r.record.class = .ideographic;
            },
        },
        .exclamation => if (loose and options.chinese_or_japanese and (cp == 0xff01 or cp == 0xff1f)) {
            r.traits.freed = .always;
        },
        .break_after, .unambiguous_hyphen => if (loose and (cp == 0x2010 or cp == 0x2013)) {
            r.traits.freed = .after_ideograph;
        },
        .inseparable => if (loose) {
            r.traits.freed = .after_inseparable;
        },
        .postfix_numeric => if (loose and options.chinese_or_japanese and wide(cp)) {
            r.traits.freed = .always;
        },
        .prefix_numeric => if (loose and options.chinese_or_japanese and wide(cp)) {
            r.traits.ends_line = true;
        },
        else => {},
    }
}

/// East_Asian_Width A, F or W, which CSS asks of prefixes and suffixes.
fn wide(cp: u21) bool {
    return switch (properties.eastAsianWidth(cp)) {
        .ambiguous, .fullwidth, .wide => true,
        .neutral, .halfwidth, .narrow => false,
    };
}

/// The classes of letters and digits but for ideographs and nonstarters. LB1
/// has read SA and AI as AL.
fn wordClass(c: Class) bool {
    return switch (c) {
        .alphabetic, .hebrew_letter, .numeric, .jl, .jv, .jt, .h2, .h3, .aksara, .aksara_prebase, .aksara_start => true,
        else => false,
    };
}

/// Whether a nonstarter is a letter: a small kana, an iteration mark.
fn nonstarterLetter(cp: u21) bool {
    return switch (properties.generalCategory(cp)) {
        .uppercase_letter, .lowercase_letter, .titlecase_letter, .modifier_letter, .other_letter => true,
        else => false,
    };
}

const Decision = enum { mandatory, allowed, prohibited };

/// The rules at the position before `r`, which ends at `end`, as `options`
/// change them. `cluster` is whether a grapheme cluster starts there, read
/// only under `.break_all`.
inline fn decideReading(comptime options: Options, b: *const Behind, r: Reading, bytes: []const u8, end: usize, cluster: bool) Decision {
    const decision = if (comptime loosens(options)) decideLoose(b, r, bytes, end) else decide(b, r.record, bytes, end);
    if (decision != .allowed) return decision;
    return switch (options.words) {
        .normal => .allowed,
        .break_all => if (cluster) .allowed else .prohibited,
        .keep_all => if (b.in_word and r.traits.in_word) .prohibited else .allowed,
    };
}

/// The rules at the position before `r` where a character beside it may be
/// one that `strictness` lets a line begin or end with. That is a break the
/// rules have with the character read as an ideograph, or as it is: "$％" may
/// break either way by its own classes, and not between a prefix and an
/// ideograph.
fn decideLoose(b: *const Behind, r: Reading, bytes: []const u8, end: usize) Decision {
    const free = switch (r.traits.freed) {
        .never => false,
        .always => true,
        .after_ideograph => b.lastIs(.ideographic),
        .after_inseparable => b.lastIs(.inseparable),
    };
    if (free or b.ends_line) {
        var record = r.record;
        if (free) record.class = .ideographic;
        var behind = b.*;
        if (b.ends_line) if (behind.last) |*last| {
            last.class = .ideographic;
        };
        const decision = decide(&behind, record, bytes, end);
        if (decision != .prohibited) return decision;
    }
    return decide(b, r.record, bytes, end);
}

/// The rules at the position before the code point `record`, which starts
/// at `at` and ends at `end`.
fn decide(b: *const Behind, record: Line, bytes: []const u8, end: usize) Decision {
    const p = b.raw;
    const c = record.class;
    // Two letters, the first as written (so an item of its own): LB28, and
    // no rule before it reads this pair. Most positions in words.
    if (letter(p) and letter(c)) return .prohibited;
    if (p == .mandatory_break) return .mandatory; // LB4
    if (p == .carriage_return and c == .line_feed) return .prohibited; // LB5
    if (p == .carriage_return or p == .line_feed or p == .next_line) return .mandatory; // LB5
    if (hard(c)) return .prohibited; // LB6
    if (c == .space or c == .zw_space) return .prohibited; // LB7
    if (b.solid != null and b.solid.?.class == .zw_space and (b.lastIs(.zw_space) or b.lastIs(.space))) return .allowed; // LB8
    if (p == .zwj) return .prohibited; // LB8a
    const left = b.last orelse aegis.assert.never("a code point has been taken in: `b.started`");
    if (attaching(c) and base(left.class)) return .prohibited; // LB9
    const r: Item = if (attaching(c)) letter_a else record; // LB10
    const l = left.class;
    const rc = r.class;
    if (rc == .word_joiner or l == .word_joiner) return .prohibited; // LB11
    if (l == .glue) return .prohibited; // LB12
    if (rc == .glue and !(l == .space or l == .hyphen or l == .unambiguous_hyphen)) return .prohibited; // LB12a
    if (rc == .close_punctuation or rc == .close_parenthesis or rc == .exclamation or rc == .break_symbols) return .prohibited; // LB13
    // Through spaces: the last item that is not one, or the start.
    const solid: Item = b.solid orelse .{ .class = .space };
    if (solid.class == .open_punctuation) return .prohibited; // LB14
    if (solid.class == .quotation and solid.initial) { // LB15a
        const s = b.before_solid;
        if (s == null) return .prohibited;
        switch (s.?.class) {
            .mandatory_break, .carriage_return, .line_feed, .next_line, .open_punctuation, .quotation, .glue, .space, .zw_space => return .prohibited,
            else => {},
        }
    }
    if (rc == .quotation and r.final) { // LB15b
        const next = ahead.first(bytes, attachedEnd(bytes, end, r));
        if (next == null) return .prohibited;
        switch (next.?.class) {
            .space, .glue, .word_joiner, .close_punctuation, .quotation, .close_parenthesis, .exclamation, .infix_numeric, .break_symbols, .mandatory_break, .carriage_return, .line_feed, .next_line, .zw_space => return .prohibited,
            else => {},
        }
    }
    if (l == .space and rc == .infix_numeric) { // LB15c
        if (ahead.first(bytes, attachedEnd(bytes, end, r))) |next| if (next.class == .numeric) return .allowed;
    }
    if (rc == .infix_numeric) return .prohibited; // LB15d
    if ((solid.class == .close_punctuation or solid.class == .close_parenthesis) and rc == .nonstarter) return .prohibited; // LB16
    if (solid.class == .break_both and rc == .break_both) return .prohibited; // LB17
    if (l == .space) return .allowed; // LB18
    return decideItems(b, left, r, bytes, end);
}

/// LB19 to LB31, which read the items around the position: `left` before
/// it, `r` after it.
fn decideItems(b: *const Behind, left: Item, r: Item, bytes: []const u8, end: usize) Decision {
    const l = left.class;
    const rc = r.class;
    if (rc == .quotation and !r.initial) return .prohibited; // LB19
    if (l == .quotation and !left.final) return .prohibited; // LB19
    if (rc == .quotation) { // LB19a
        if (!left.east_asian) return .prohibited;
        const next = ahead.first(bytes, attachedEnd(bytes, end, r));
        if (next == null or !next.?.east_asian) return .prohibited;
    }
    if (l == .quotation) {
        if (!r.east_asian) return .prohibited;
        if (b.before == null or !b.before.?.east_asian) return .prohibited;
    }
    if (rc == .contingent_break or l == .contingent_break) return .allowed; // LB20
    if ((l == .hyphen or l == .unambiguous_hyphen) and letter(rc)) { // LB20a
        const s = b.before;
        if (s == null) return .prohibited;
        switch (s.?.class) {
            .mandatory_break, .carriage_return, .line_feed, .next_line, .space, .zw_space, .contingent_break, .glue => return .prohibited,
            else => {},
        }
    }
    if (rc == .break_after or rc == .unambiguous_hyphen or rc == .hyphen or rc == .nonstarter) return .prohibited; // LB21
    if (l == .break_before) return .prohibited; // LB21
    if ((l == .hyphen or l == .unambiguous_hyphen) and rc != .hebrew_letter and b.before != null and b.before.?.class == .hebrew_letter) return .prohibited; // LB21a
    if (l == .break_symbols and rc == .hebrew_letter) return .prohibited; // LB21b
    if (rc == .inseparable) return .prohibited; // LB22
    if (letter(l) and rc == .numeric) return .prohibited; // LB23
    if (l == .numeric and letter(rc)) return .prohibited; // LB23
    if (l == .prefix_numeric and (rc == .ideographic or rc == .e_base or rc == .e_modifier)) return .prohibited; // LB23a
    if ((l == .ideographic or l == .e_base or l == .e_modifier) and rc == .postfix_numeric) return .prohibited; // LB23a
    if ((l == .prefix_numeric or l == .postfix_numeric) and letter(rc)) return .prohibited; // LB24
    if (letter(l) and (rc == .prefix_numeric or rc == .postfix_numeric)) return .prohibited; // LB24
    // LB25.
    if (b.number != .none and (rc == .postfix_numeric or rc == .prefix_numeric)) return .prohibited;
    if (b.number == .digits and rc == .numeric) return .prohibited;
    if ((l == .postfix_numeric or l == .prefix_numeric) and rc == .open_punctuation) {
        if (ahead.first(bytes, attachedEnd(bytes, end, r))) |next| {
            if (next.class == .numeric) return .prohibited;
            if (next.class == .infix_numeric) if (ahead.second(bytes, attachedEnd(bytes, end, r))) |second| if (second.class == .numeric) return .prohibited;
        }
    }
    if ((l == .postfix_numeric or l == .prefix_numeric or l == .hyphen or l == .infix_numeric) and rc == .numeric) return .prohibited;
    // LB26, LB27: Korean syllable blocks.
    if (l == .jl and (rc == .jl or rc == .jv or rc == .h2 or rc == .h3)) return .prohibited;
    if ((l == .jv or l == .h2) and (rc == .jv or rc == .jt)) return .prohibited;
    if ((l == .jt or l == .h3) and rc == .jt) return .prohibited;
    if (hangul(l) and rc == .postfix_numeric) return .prohibited;
    if (l == .prefix_numeric and hangul(rc)) return .prohibited;
    if (letter(l) and letter(rc)) return .prohibited; // LB28
    // LB28a: Brahmic orthographic syllables.
    if (l == .aksara_prebase and aksara(r)) return .prohibited;
    if (aksara(left) and (rc == .virama_final or rc == .virama)) return .prohibited;
    if (l == .virama and (rc == .aksara or r.dotted_circle) and b.before != null and aksara(b.before.?)) return .prohibited;
    if (aksara(left) and aksara(r)) {
        if (ahead.first(bytes, attachedEnd(bytes, end, r))) |next| if (next.class == .virama_final) return .prohibited;
    }
    if (l == .infix_numeric and letter(rc)) return .prohibited; // LB29
    // LB30.
    if ((letter(l) or l == .numeric) and rc == .open_punctuation and !r.east_asian) return .prohibited;
    if (l == .close_parenthesis and !left.east_asian and (letter(rc) or rc == .numeric)) return .prohibited;
    if (l == .regional_indicator and rc == .regional_indicator and b.ri_odd) return .prohibited; // LB30a
    if (rc == .e_modifier and (l == .e_base or left.pictographic_unassigned)) return .prohibited; // LB30b
    return .allowed; // LB31
}

/// What comes after the item at a position, read only when a rule asks, and by
/// its own class whatever the options: a digit is one here, so that a space
/// before ".5" stays a place to break under `.break_all`.
const ahead = struct {
    fn first(text: []const u8, from: usize) ?Item {
        const n = itemAt(text, from) orelse return null;
        return n.item;
    }
    fn second(text: []const u8, from: usize) ?Item {
        const n = itemAt(text, from) orelse return null;
        const m = itemAt(text, n.end) orelse return null;
        return m.item;
    }
};

/// Where the marks attached to `r` (ending at `end`) end: LB9 joins them to
/// it, so what is ahead of `r` starts there.
fn attachedEnd(bytes: []const u8, end: usize, r: Item) usize {
    if (!base(r.class) or attaching(r.class)) return end;
    var at = end;
    while (at < bytes.len) {
        const n = readLine(bytes[at..]);
        if (!attaching(n.record.class)) break;
        at += n.len;
    }
    return at;
}

/// The line break opportunities of a string as `options` have them, in order:
/// each segment ends where a line may break. `Iterator(.{})`, which `iterate`
/// gives, is UAX #14's default rules.
pub fn Iterator(comptime options: Options) type {
    return struct {
        const Self = @This();

        bytes: []const u8,
        /// Private: where the next segment starts; `offset` reads it.
        start: usize = 0,
        /// Private: where the next undecided code point starts.
        at: usize = 0,
        /// Private: the context behind `at`.
        behind: Behind = .{},
        /// Private: where clusters start, for `.break_all`.
        clusters: if (options.words == .break_all) grapheme.Breaker(.{}) else void = if (options.words == .break_all) .{} else {},

        pub fn init(bytes: []const u8) Self {
            return .{ .bytes = bytes };
        }

        /// Where the next segment starts.
        pub fn offset(it: *const Self) domains.Bytes {
            return .fromRaw(it.start);
        }

        /// The next segment, or null at the end.
        pub fn next(it: *Self) ?[]const u8 {
            const b = it.nextBreak() orelse return null;
            return b.span.of(it.bytes);
        }

        /// The next segment's byte range, or null at the end.
        pub fn nextSpan(it: *Self) ?Span {
            const b = it.nextBreak() orelse return null;
            return b.span;
        }

        /// The next segment and whether the line must end after it, or null at
        /// the end.
        pub fn nextBreak(it: *Self) ?Break {
            const bytes = it.bytes;
            const start = it.start;
            if (start >= bytes.len) return null;
            while (it.at < bytes.len) {
                const at = it.at;
                const n = read(options, bytes[at..]);
                const cluster = if (options.words == .break_all) it.clusters.next(n.code_point) else true;
                const decision: Decision = if (it.behind.started) decideReading(options, &it.behind, n, bytes, at + n.len, cluster) else .prohibited;
                it.behind.push(n.record, n.traits);
                it.at = at + n.len;
                if (decision != .prohibited and at > start) {
                    it.start = at;
                    return .{ .span = .{ .start = .fromRaw(start), .end = .fromRaw(at) }, .mandatory = decision == .mandatory };
                }
            }
            it.start = bytes.len;
            return .{ .span = .{ .start = .fromRaw(start), .end = .fromRaw(bytes.len) }, .mandatory = hard(it.behind.raw) };
        }
    };
}

/// The line break opportunities of `bytes` by UAX #14's default rules.
pub fn iterate(bytes: []const u8) Iterator(.{}) {
    return .init(bytes);
}

test "breaks of a sentence" {
    var it = iterate("The (quick) fox\u{2014}a \u{201c}test\u{201d}, $12.50 each.\nNext");
    const want = [_][]const u8{ "The ", "(quick) ", "fox", "\u{2014}", "a ", "\u{201c}test\u{201d}, ", "$12.50 ", "each.\n", "Next" };
    for (want) |w| try std.testing.expectEqualStrings(w, it.next().?);
    try std.testing.expectEqual(null, it.next());
    var hard_break = iterate("a\r\nb");
    try std.testing.expect(hard_break.nextBreak().?.mandatory);
    try std.testing.expect(!hard_break.nextBreak().?.mandatory);
}

/// The segments of `text` under `options`, joined by "|".
fn expectBreaks(comptime options: Options, want: []const u8, text: []const u8) !void {
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    var it: Iterator(options) = .init(text);
    while (it.nextSpan()) |span| {
        if (span.start.compare(.fromRaw(0)) != .eq) try w.writeByte('|');
        try w.writeAll(span.of(text));
    }
    try std.testing.expectEqualStrings(want, w.buffered());
}

// What CSS Text 3 lists in §5.2, character by character.
test "strictness" {
    const normal: Options = .{ .strictness = .normal };
    const loose: Options = .{ .strictness = .loose };
    const normal_cj: Options = .{ .strictness = .normal, .chinese_or_japanese = true };
    const loose_cj: Options = .{ .strictness = .loose, .chinese_or_japanese = true };
    // Small kana and the prolonged sound mark.
    const ramen = "\u{30e9}\u{30fc}\u{30e1}\u{30f3}";
    try expectBreaks(.{}, "\u{30e9}\u{30fc}|\u{30e1}|\u{30f3}", ramen);
    try expectBreaks(normal, "\u{30e9}\u{30fc}|\u{30e1}|\u{30f3}", ramen);
    try expectBreaks(normal_cj, "\u{30e9}\u{30fc}|\u{30e1}|\u{30f3}", ramen);
    try expectBreaks(loose, "\u{30e9}|\u{30fc}|\u{30e1}|\u{30f3}", ramen);
    // The wave dash.
    try expectBreaks(normal, "\u{4e8c}\u{301c}|\u{4e09}", "\u{4e8c}\u{301c}\u{4e09}");
    try expectBreaks(normal_cj, "\u{4e8c}|\u{301c}|\u{4e09}", "\u{4e8c}\u{301c}\u{4e09}");
    try expectBreaks(.{ .chinese_or_japanese = true }, "\u{4e8c}\u{301c}|\u{4e09}", "\u{4e8c}\u{301c}\u{4e09}");
    // Iteration marks, leaders, and hyphens after an ideograph.
    try expectBreaks(normal_cj, "\u{6614}\u{3005}", "\u{6614}\u{3005}");
    try expectBreaks(loose, "\u{6614}|\u{3005}", "\u{6614}\u{3005}");
    try expectBreaks(normal_cj, "\u{6614}\u{2026}\u{2026}", "\u{6614}\u{2026}\u{2026}");
    try expectBreaks(loose, "\u{6614}\u{2026}|\u{2026}", "\u{6614}\u{2026}\u{2026}");
    try expectBreaks(normal_cj, "\u{6614}\u{2010}|\u{6614}", "\u{6614}\u{2010}\u{6614}");
    try expectBreaks(loose, "\u{6614}|\u{2010}|\u{6614}", "\u{6614}\u{2010}\u{6614}");
    try expectBreaks(loose, "a\u{2013}|b", "a\u{2013}b");
    // Centered marks, wide suffixes and prefixes, in Chinese or Japanese.
    try expectBreaks(loose, "\u{6614}\u{ff01}|\u{6614}", "\u{6614}\u{ff01}\u{6614}");
    try expectBreaks(loose_cj, "\u{6614}|\u{ff01}|\u{6614}", "\u{6614}\u{ff01}\u{6614}");
    try expectBreaks(loose_cj, "\u{6614}|\u{30fb}|\u{6614}", "\u{6614}\u{30fb}\u{6614}");
    try expectBreaks(loose, "\u{ffe5}\u{ff15}\u{ff05}", "\u{ffe5}\u{ff15}\u{ff05}");
    try expectBreaks(loose_cj, "\u{ffe5}|\u{ff15}|\u{ff05}", "\u{ffe5}\u{ff15}\u{ff05}");
    // What the default rules break between, a looser line does too.
    for ([_][]const u8{ "$\u{ff05}", "\u{20ac}%" }, [_][]const u8{ "$|\u{ff05}", "\u{20ac}|%" }) |text, want| {
        try expectBreaks(.{}, want, text);
        try expectBreaks(loose_cj, want, text);
    }
    // Narrow ones hold, and so does what an opening bracket holds.
    try expectBreaks(loose_cj, "$5%", "$5%");
    try expectBreaks(loose_cj, "\u{ff08}\u{ff01}\u{ff09}", "\u{ff08}\u{ff01}\u{ff09}");
}

test "breaks within words, and none between them" {
    const all: Options = .{ .words = .break_all };
    const keep: Options = .{ .words = .keep_all };
    try expectBreaks(all, "w|o|r|d |1|2", "word 12");
    try expectBreaks(all, "\u{5b57}|(a), |b", "\u{5b57}(a), b");
    try expectBreaks(all, "a |.|5", "a .5");
    // A cluster holds: a letter and its accent, a syllable of jamo.
    try expectBreaks(all, "e\u{301}|a", "e\u{301}a");
    try expectBreaks(all, "\u{1100}\u{1161}|\u{1102}\u{1161}", "\u{1100}\u{1161}\u{1102}\u{1161}");
    // No line begins with a small kana for it.
    try expectBreaks(all, "\u{30e9}\u{30fc}|a|b", "\u{30e9}\u{30fc}ab");
    const korean = "\u{d55c}\u{ad6d} \u{b2e8}\u{c5b4}";
    try expectBreaks(.{}, "\u{d55c}|\u{ad6d} |\u{b2e8}|\u{c5b4}", korean);
    try expectBreaks(keep, "\u{d55c}\u{ad6d} |\u{b2e8}\u{c5b4}", korean);
    // Punctuation is still a place to break, and strictness is not.
    try expectBreaks(keep, "\u{65e5}\u{672c}\u{3001}|\u{4e2d}a", "\u{65e5}\u{672c}\u{3001}\u{4e2d}a");
    try expectBreaks(.{ .words = .keep_all, .strictness = .loose }, "\u{6614}\u{3005}\u{30e9}\u{30fc}\u{30e1}", "\u{6614}\u{3005}\u{30e9}\u{30fc}\u{30e1}");
}
