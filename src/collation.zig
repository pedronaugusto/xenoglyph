//! Collation: the Unicode Collation Algorithm (UTS #10) with CLDR's root
//! collation (CLDR 49, UCA 18.0.0), the order a language with no tailoring
//! sorts in, or that order as a `Tailoring` changes it, which `tailoring.zig`
//! reads from a language's rules. `compare` orders two texts and `sortKey`
//! writes bytes that compare as their texts do; `find` finds what `compare`
//! calls equal, so without case or accents as the strength says. None of them
//! allocates. Input is any UTF-8, read in NFD (UTS #10 step 1), ill-formed
//! bytes as U+FFFD.
const std = @import("std");
const aegis = @import("aegis");
const data = @import("data.zig");
const domains = @import("domains.zig");
const grapheme = @import("grapheme.zig");
const normalize = @import("normalize.zig");
const canonical = @import("canonical.zig");
const properties = @import("properties.zig");

const Span = domains.Span;
const Writer = std.Io.Writer;
const tables = data.collation;

/// The release of CLDR whose root collation this is, `49`. A language's rules are written over the root of their own
/// release.
pub const cldr_version = tables.cldr_version;

/// How many levels decide: two texts that differ only beyond `strength`
/// compare equal.
pub const Strength = enum {
    /// Base letters: "a" = "á" = "A".
    primary,
    /// Accents: "a" < "á", "a" = "A".
    secondary,
    /// Case and variants: "a" < "A".
    tertiary,
    /// With `.shifted`, the punctuation and spaces set aside: "ab" < "a-b".
    /// With a tailoring, what its rules have by `<<<<`: hiragana before
    /// katakana in Japanese.
    quaternary,
    /// Then the texts' code points in NFD: canonically equivalent texts
    /// alone compare equal.
    identical,
};

pub const Options = struct {
    strength: Strength = .tertiary,
    /// `.non_ignorable` (CLDR's default) weighs spaces and punctuation as
    /// any character; `.shifted` sets them aside to the quaternary level, so
    /// "di Silva" and "diSilva" sort together (UTS #10 §4). CLDR's variable
    /// top is the end of the punctuation.
    alternate: enum { non_ignorable, shifted } = .non_ignorable,
    /// At the tertiary level, uppercase before lowercase (`.upper`) or
    /// lowercase first (`.lower`); `.off` keeps the table's order, lowercase
    /// first for most characters.
    case_first: enum { off, upper, lower } = .off,
    /// A level of case alone between the secondary and the tertiary, so that
    /// case decides before the other tertiary differences, and at
    /// `.primary` or `.secondary` strength case still counts.
    case_level: bool = false,
    /// A run of decimal digits, however long, weighs as the number it writes
    /// ("2" < "10"), leading zeros aside (CLDR's `kn`).
    numeric: bool = false,
    /// At the secondary level, the accents from the end of the text: "côte"
    /// before "coté", as Canadian French sorts them (CLDR's `backwards 2`).
    backwards: bool = false,
    /// The order of a language, where it is not the root's. It stays the
    /// caller's, and must outlive the call. `Tailoring.options` gives it
    /// with the settings its rules ask for.
    tailoring: ?*const Tailoring = null,
};

/// One collation element as the levels read it. Each weight is the root
/// table's in the high half; the low half is the place a tailoring gives after
/// that weight, or in the elements of a number, under `numeric`, tells them
/// apart. Otherwise it is 0.
pub const Element = struct {
    primary: u32,
    secondary: u32,
    tertiary: u32,
    variable: bool,
    case: Case = .of_weight,
    /// The place `<<<<` gives after what is alike at the levels before; no
    /// element of the root has one.
    quaternary: u16 = 0,

    /// The case the case level and `case_first` read.
    pub const Case = enum {
        /// What the tertiary weight says, as for every element of the root.
        of_weight,
        lower,
        /// Of a tailored sequence with both: "Ch".
        mixed,
        upper,
    };

    /// The secondary and tertiary weight of an element with nothing special.
    pub const common_secondary: u32 = 0x20 << 16;
    pub const common_tertiary: u32 = 0x02 << 16;

    fn unpack(e: u32) Element {
        return .{
            .primary = e & 0xffff0000,
            .secondary = ((e >> 7) & 0x1ff) << 16,
            .tertiary = ((e >> 2) & 0x1f) << 16,
            .variable = e & 1 != 0,
        };
    }

    /// The case, read from the tertiary weight where that says it.
    pub fn cased(e: Element) Case {
        if (e.case != .of_weight) return e.case;
        return if (upper(@intCast(e.tertiary >> 16))) .upper else .lower;
    }

    /// Whether this is the second element of an implicit weight: a primary
    /// alone, which goes on from the first's and is no character's own.
    pub fn continues(e: Element) bool {
        return e.primary != 0 and e.secondary == 0;
    }
};

/// The one element `cp` alone has in the root table, or null where it has
/// several or no entry.
pub fn rootElement(cp: u21) ?Element {
    const value = tables.collation.get(cp);
    if (value & 2 != 0) return Element.unpack(value & ~@as(u32, 2));
    if ((value >> 2) & 0x1f != 1) return null;
    return Element.unpack(tables.elements[value >> 7]);
}

/// A language's order as changes to the root's: sequences of code points that
/// weigh otherwise, and blocks of scripts that sort elsewhere. Made by
/// `tailoring.parse`, in the caller's buffers.
pub const Tailoring = struct {
    /// Private: the sequences, in NFD, sorted by their code points; each once.
    entries: []const Entry = &.{},
    /// Private: what `Entry.key` and `Entry.elements` index.
    code_points: []const u21 = &.{},
    elements: []const Element = &.{},
    /// Private: the ASCII characters any sequence holds.
    ascii: std.bit_set.Static(128) = .empty,
    /// Private: where `[reorder]` puts blocks of primary weights.
    moves: aegis.bounded.Array(Move, max_moves) = .init,
    /// Private: the characters `[suppressContractions]` names, first to last.
    suppressed: aegis.bounded.Array([2]u21, max_suppressed) = .init,
    /// Private: whether a rule has `<<<<`.
    quaternary: bool = false,
    /// Private: the settings the rules ask for.
    asked: Options = .{},

    /// The most code points a tailored sequence has, in NFD.
    pub const max_sequence = 16;
    /// The most scripts `[reorder]` names.
    pub const max_scripts = 16;
    /// The most characters and ranges the rules' `[suppressContractions]` name.
    pub const max_suppressed = 16;
    /// The groups before the scripts, the scripts named, and the blocks between
    /// them.
    const max_moves = (2 * max_scripts) + 6;

    /// A sequence and its elements, each a run of the arrays beside it.
    pub const Entry = struct {
        key: u32,
        elements: u32 = unplaced,
        key_len: u8,
        elements_len: u8 = 0,
        /// Of the key, how much is the prefix a rule has before `|`.
        prefix_len: u8 = 0,

        /// `elements` of a sequence whose rule `parse` has still to come to.
        pub const unplaced = std.math.maxInt(u32);

        fn placed(entry: Entry) bool {
            return entry.elements != unplaced;
        }
    };

    /// The primary weights whose high half is from `first` up to `end`, moved
    /// to begin at `to`.
    pub const Move = struct { first: u16, end: u16, to: u16 };

    /// The options the rules ask for (`[caseFirst upper]`, `[backwards 2]`),
    /// with this tailoring: what the language sorts by. `t` must outlive them.
    pub fn options(t: *const Tailoring) Options {
        var o = t.asked;
        o.tailoring = t;
        return o;
    }

    fn keyOf(t: *const Tailoring, entry: Entry) []const u21 {
        return t.code_points[entry.key..][0..entry.key_len];
    }

    /// The first of `range`, whose sequences are alike before `at`, with
    /// `cp` or more there; one that ends before `at` has less.
    fn firstAt(t: *const Tailoring, range: []const Entry, at: usize, cp: u21) usize {
        var low: usize = 0;
        var high: usize = range.len;
        while (low < high) {
            const mid = low + (high - low) / 2;
            const key = t.keyOf(range[mid]);
            if (at >= key.len or key[at] < cp) low = mid + 1 else high = mid;
        }
        return low;
    }

    /// The part of `range`, whose sequences are alike before `at`, with `cp`
    /// there. The one that ends with it, if there is one, is the first.
    fn narrowed(t: *const Tailoring, range: []const Entry, at: usize, cp: u21) []const Entry {
        const rest = range[t.firstAt(range, at, cp)..];
        return rest[0..t.firstAt(rest, at, cp + 1)];
    }

    /// Whether a sequence begins with `cp`.
    fn begins(t: *const Tailoring, cp: u21) bool {
        if (cp < 0x80 and !t.ascii.isSet(cp)) return false;
        return t.narrowed(t.entries, 0, cp).len > 0;
    }

    fn find(t: *const Tailoring, sequence: []const u21) ?Entry {
        var range = t.entries;
        for (sequence, 0..) |cp, at| range = t.narrowed(range, at, cp);
        return if (range.len > 0 and range[0].key_len == sequence.len and range[0].placed()) range[0] else null;
    }

    /// Whether `[suppressContractions]` names `cp`.
    pub fn suppresses(t: *const Tailoring, cp: u21) bool {
        for (t.suppressed.constItems()) |range| if (cp >= range[0] and cp <= range[1]) return true;
        return false;
    }

    /// `e` with its primary weight where `[reorder]` puts it.
    fn moved(t: *const Tailoring, e: Element) Element {
        if (e.continues()) return e;
        // A number's go with the digits, though their high half is the primary
        // of the character below them.
        const digits = e.primary > number_primary and e.primary < zero_primary;
        const high = (e.primary >> 16) + @intFromBool(digits);
        for (t.moves.constItems()) |m| if (high >= m.first and high < m.end) {
            var out = e;
            out.primary = ((high - m.first + m.to - @intFromBool(digits)) << 16) | (e.primary & 0xffff);
            return out;
        };
        return e;
    }
};

/// The base weights of implicit primaries (UTS #10 §10.1.3), each block's
/// code points 2^15 to a weight.
pub const han_core_base = 0xfb40;
const han_other_base = 0xfb80;
pub const unassigned_base = 0xfbc0;
/// The first of the scripts whose weights are implicit but for Han's.
pub const implicit_base = 0xfb00;
/// Past the last implicit weight: U+10FFFF's.
pub const implicit_end = unassigned_base + (0x10ffff >> 15) + 1;

/// The primary of the digit zero; every decimal digit's primary is zero's
/// plus its value.
pub const zero_primary = Element.unpack(tables.collation.get('0') & ~@as(u32, 2)).primary;

/// The high half of a number's primaries: the primary just below the digit
/// zero's, so a number sorts after every character below the digits and
/// before every one with a digit's primary that is no decimal digit (U+2070
/// SUPERSCRIPT ZERO, U+24EA CIRCLED DIGIT ZERO), as ICU's numeric
/// primaries do. No character has a low half, so a number's never meets
/// one's.
pub const number_primary = zero_primary - (1 << 16);

/// An element of a number, `low` telling it from the others: never 0, which
/// a character's primary has there.
fn numberElement(low: u16) Element {
    return .{ .primary = number_primary | low, .secondary = Element.common_secondary, .tertiary = Element.common_tertiary, .variable = false };
}

/// The least count of digits that takes more than one element.
const long_count = 0xffff;

/// The non-starters after a contraction's starter that discontiguous
/// matching looks through, as many as normalization orders at once.
const window = 32;

/// The most elements one sequence has: a text's own, or a tailored one.
pub const max_elements = 32;

/// What a sequence of code points weighs: a value of the root table, or a
/// tailoring's entry.
const Found = union(enum) { root: u32, tailored: Tailoring.Entry };

/// The collation elements of a text, in order (UTS #10 steps 2 and 3).
pub const Elements = struct {
    source: normalize.Iterator(.nfd),
    numeric: bool,
    tailoring: ?*const Tailoring,
    /// Code points read ahead of where the elements are, the next first.
    ahead: [window + 2]u21 = undefined,
    ahead_len: usize = 0,
    /// Elements made and not yet given, the next at `pending_at`.
    pending: [max_elements]Element = undefined,
    pending_at: usize = 0,
    pending_len: usize = 0,
    /// Under `numeric`, the digits of a number still to give: how many, and
    /// the first, read already.
    number_left: usize = 0,
    number_head: ?u8 = null,

    /// The elements of `text`, by the `numeric` and `tailoring` of `options`;
    /// the others are the levels', which read elements.
    pub fn init(text: []const u8, options: Options) Elements {
        return .{ .source = .init(text), .numeric = options.numeric, .tailoring = options.tailoring };
    }

    /// The next element, or null at the end; one an ignorable has is all 0.
    pub fn next(e: *Elements) ?Element {
        while (true) {
            if (e.pending_at < e.pending_len) {
                e.pending_at += 1;
                const element = e.pending[e.pending_at - 1];
                return if (e.tailoring) |t| t.moved(element) else element;
            }
            if (e.number_left != 0) return e.nextDigits();
            const cp = e.read() orelse return null;
            e.pending_at = 0;
            e.pending_len = 0;
            if (e.numeric) if (digitValue(cp)) |value| {
                e.number(value);
                continue;
            };
            const value = tables.collation.get(cp);
            const tailored = if (e.tailoring) |t| t.begins(cp) else false;
            const found: Found = if (tailored or startsContraction(value)) e.contraction(cp, value) else .{ .root = value };
            switch (found) {
                .root => |v| if (v == 0) e.implicit(cp) else e.put(v),
                .tailored => |entry| e.putTailored(entry),
            }
        }
    }

    /// The next code point of the text, from those read ahead first.
    fn read(e: *Elements) ?u21 {
        if (e.ahead_len == 0) return e.source.next();
        const cp = e.ahead[0];
        @memmove(e.ahead[0 .. e.ahead_len - 1], e.ahead[1..e.ahead_len]);
        e.ahead_len -= 1;
        return cp;
    }

    /// Reads ahead until `count` code points are there; false at the end.
    fn fill(e: *Elements, count: usize) bool {
        while (e.ahead_len < count) {
            e.ahead[e.ahead_len] = e.source.next() orelse return false;
            e.ahead_len += 1;
        }
        return true;
    }

    fn drop(e: *Elements, at: usize) void {
        @memmove(e.ahead[at .. e.ahead_len - 1], e.ahead[at + 1 .. e.ahead_len]);
        e.ahead_len -= 1;
    }

    /// The longest contraction `starter` begins, contiguous then extended by
    /// unblocked non-starters after it (UTS #10 S2.1), or `starter` alone,
    /// whose value in the root table is `own`. Of two alike the tailoring's
    /// is taken.
    fn contraction(e: *Elements, starter: u21, own: u32) Found {
        var matched: [Tailoring.max_sequence]u21 = undefined;
        matched[0] = starter;
        var len: usize = 1;
        var found: Found = .{ .root = if (startsContraction(own)) own & ~@as(u32, 1) else own };
        if (e.tailoring) |t| if (e.longestTailored(t, starter)) |entry| {
            found = .{ .tailored = entry };
            len = entry.key_len;
        };
        // Contiguous: the longest of the next one or two code points.
        if (startsContraction(own)) {
            var take: usize = 2;
            while (take >= len) : (take -= 1) {
                if (!e.fill(take)) continue;
                if (e.rootSequence(starter, e.ahead[0..take])) |v| {
                    found = .{ .root = v };
                    len = 1 + take;
                    break;
                }
            }
        }
        @memcpy(matched[1..len], e.ahead[0 .. len - 1]);
        for (1..len) |_| _ = e.read();
        // Discontiguous: each non-starter no code point between blocks.
        const most: usize = if (e.tailoring == null) root_sequence else Tailoring.max_sequence;
        var at: usize = 0;
        var highest: u8 = 0;
        while (len < most and at < window and e.fill(at + 1)) {
            const class = canonical.combiningClass(e.ahead[at]);
            if (class == 0) break;
            if (class > highest) {
                matched[len] = e.ahead[at];
                if (e.sequence(matched[0 .. len + 1])) |v| {
                    found = v;
                    len += 1;
                    e.drop(at);
                    continue;
                }
                highest = class;
            }
            at += 1;
        }
        return found;
    }

    /// The longest of the tailoring's sequences that the text has at
    /// `starter`, read ahead only while one still can be.
    fn longestTailored(e: *Elements, t: *const Tailoring, starter: u21) ?Tailoring.Entry {
        var longest: ?Tailoring.Entry = null;
        var range = t.narrowed(t.entries, 0, starter);
        var len: usize = 1;
        while (range.len > 0) : (len += 1) {
            if (range[0].key_len == len and range[0].placed()) longest = range[0];
            if (len == Tailoring.max_sequence or !e.fill(len)) break;
            range = t.narrowed(range, len, e.ahead[len - 1]);
        }
        return longest;
    }

    /// What `code_points`, two or more, weigh together, if they do.
    fn sequence(e: *const Elements, code_points: []const u21) ?Found {
        if (e.tailoring) |t| if (t.find(code_points)) |entry| return .{ .tailored = entry };
        if (code_points.len > root_sequence) return null;
        return .{ .root = e.rootSequence(code_points[0], code_points[1..]) orelse return null };
    }

    /// What the root table has `starter` and `rest` weigh together, but for
    /// those the tailoring suppresses.
    fn rootSequence(e: *const Elements, starter: u21, rest: []const u21) ?u32 {
        if (e.tailoring) |t| {
            if (t.suppresses(starter)) return null;
            // CLDR has the root's "l·" as a middle dot after the prefix "l".
            if (rest.len == 1 and rest[0] == middle_dot and t.suppresses(middle_dot)) return null;
        }
        return suffix(starter, rest);
    }

    fn putTailored(e: *Elements, entry: Tailoring.Entry) void {
        const t = e.tailoring orelse aegis.assert.never("an entry is a tailoring's");
        const run = t.elements[entry.elements..][0..entry.elements_len];
        @memcpy(e.pending[0..run.len], run);
        e.pending_len = run.len;
    }

    fn put(e: *Elements, value: u32) void {
        if (value & 2 != 0) {
            e.pending[0] = .unpack(value & ~@as(u32, 2));
            e.pending_len = 1;
            return;
        }
        const run = tables.elements[value >> 7 ..][0 .. (value >> 2) & 0x1f];
        for (run, 0..) |packed_element, k| e.pending[k] = .unpack(packed_element);
        e.pending_len = run.len;
    }

    /// A code point with no entry: two elements made from its value (UTS #10
    /// §10.1).
    fn implicit(e: *Elements, cp: u21) void {
        var high: u32 = undefined;
        var low: u32 = undefined;
        weighed: {
            for (tables.implicit_ranges) |r| if (cp >= r[0] and cp <= r[1]) {
                high = r[2];
                low = (cp - r[3]) | 0x8000;
                break :weighed;
            };
            const base: u32 = if (!unifiedIdeograph(cp))
                unassigned_base
            else if ((cp >= 0x4e00 and cp <= 0x9fff) or (cp >= 0xf900 and cp <= 0xfaff))
                // The CJK Unified Ideographs and CJK Compatibility Ideographs blocks.
                han_core_base
            else
                han_other_base;
            high = base + (cp >> 15);
            low = (cp & 0x7fff) | 0x8000;
        }
        e.pending[0] = .{ .primary = high << 16, .secondary = Element.common_secondary, .tertiary = Element.common_tertiary, .variable = false };
        e.pending[1] = .{ .primary = low << 16, .secondary = 0, .tertiary = 0, .variable = false };
        e.pending_len = 2;
    }

    /// A run of decimal digits as one number: its first elements say how
    /// many digits it has past its leading zeros, the rest give them two at
    /// a time.
    fn number(e: *Elements, first: u8) void {
        var value = first;
        // Leading zeros count for nothing, but a number of zeros is zero.
        while (value == 0) {
            if (!e.fill(1)) break;
            const after = digitValue(e.ahead[0]) orelse break;
            _ = e.read();
            value = after;
        }
        e.number_left = 1 + e.countDigits();
        e.number_head = value;
        e.putCount(e.number_left);
    }

    /// The elements of a number's count of digits: one below `long_count`.
    /// From there on `long_count` itself, which sorts after every such count,
    /// then the count's 64 bits in five elements of 15, the highest first, so
    /// that a longer number still sorts after a shorter one.
    fn putCount(e: *Elements, digits: usize) void {
        if (digits < long_count) {
            e.pending[0] = numberElement(@intCast(digits));
            e.pending_len = 1;
            return;
        }
        e.pending[0] = numberElement(long_count);
        const bits: u64 = digits;
        for ([_]u6{ 60, 45, 30, 15, 0 }, e.pending[1..6]) |shift, *out| out.* = numberElement(1 + @as(u16, @as(u15, @truncate(bits >> shift))));
        e.pending_len = 6;
    }

    /// How many digits follow: those read ahead, then the rest counted on a
    /// copy of the source.
    fn countDigits(e: *Elements) usize {
        var count: usize = 0;
        for (e.ahead[0..e.ahead_len]) |cp| {
            if (digitValue(cp) == null) return count;
            count += 1;
        }
        var copy = e.source;
        while (copy.next()) |cp| : (count += 1) {
            if (digitValue(cp) == null) break;
        }
        return count;
    }

    /// The next two digits of a number as one element, a zero after the last
    /// where only one is left.
    fn nextDigits(e: *Elements) Element {
        const high = e.number_head orelse e.countedDigit();
        e.number_head = null;
        e.number_left -= 1;
        var low: u8 = 0;
        if (e.number_left != 0) {
            low = e.countedDigit();
            e.number_left -= 1;
        }
        return numberElement(1 + @as(u16, high) * 10 + low);
    }

    /// The next of the digits `countDigits` counted ahead.
    fn countedDigit(e: *Elements) u8 {
        const cp = e.read() orelse aegis.assert.never("a counted digit lies ahead");
        return digitValue(cp) orelse aegis.assert.never("what countDigits counted is a digit");
    }
};

/// U+0387 decomposes to it.
const middle_dot = 0xb7;

/// The most code points a contraction of the root table has.
const root_sequence = 3;

/// Whether a value of the root table is that of a code point that begins a
/// contraction.
fn startsContraction(value: u32) bool {
    return value & 3 == 1;
}

/// The levels, in the order they decide.
const Level = enum { primary, secondary, case, tertiary, quaternary };

/// The tertiary weights of uppercase: capital, wide, compatibility, font
/// and circled capitals, and the normal (not small) kana (UTS #10 §7.3's
/// tertiary table).
fn upper(tertiary: u8) bool {
    return switch (tertiary) {
        0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0e, 0x11, 0x12, 0x1d => true,
        else => false,
    };
}

/// A text's weights at one level, the zero ones left out, with the
/// variable weighting applied (UTS #10 §4).
fn Weights(comptime level: Level) type {
    return struct {
        const Self = @This();

        elements: Elements,
        options: Options,
        after_variable: bool = false,

        fn init(text: []const u8, options: Options) Self {
            return .{ .elements = .init(text, options), .options = options };
        }

        /// How many weights are left; they are not taken.
        fn count(w: *const Self) usize {
            var copy = w.*;
            var n: usize = 0;
            while (copy.next()) |_| n += 1;
            return n;
        }

        /// Takes `n` weights, which are there.
        fn skip(w: *Self, n: usize) void {
            for (0..n) |_| if (w.next() == null) aegis.assert.never("the weights skipped were counted");
        }

        /// The next nonzero weight at the level, or null at the end.
        fn next(w: *Self) ?u32 {
            while (w.elements.next()) |e| {
                const weight = weigh(level, e, w.options, &w.after_variable);
                if (weight != 0) return weight;
            }
            return null;
        }
    };
}

/// What `e` weighs at `level`, 0 where nothing. `after_variable`, which one
/// text's elements share, says whether the last element with a primary was
/// variable, so that the ignorables after it are ignored at every level; more
/// than one level may ask for the same element.
fn weigh(comptime level: Level, e: Element, options: Options, after_variable: *bool) u32 {
    if (options.alternate == .shifted) {
        if (e.variable and e.primary != 0) {
            after_variable.* = true;
            return if (level == .quaternary) e.primary else 0;
        }
        if (e.primary == 0 and after_variable.*) return 0;
        if (e.primary != 0) after_variable.* = false;
    }
    return switch (level) {
        .primary => e.primary,
        .secondary => e.secondary,
        .case => if (e.primary == 0 or e.tertiary == 0) 0 else 1 + caseRank(e, options),
        .tertiary => if (e.tertiary == 0 or options.case_first == .off) e.tertiary else (caseRank(e, options) << 21) | e.tertiary,
        .quaternary => if (e.primary == 0 and e.secondary == 0 and e.tertiary == 0) 0 else 0xffff0000 | @as(u32, e.quaternary),
    };
}

/// Where an element's case comes among the cases, from 0. Mixed case is a
/// tailoring's alone, and only with one is there a place for it between.
fn caseRank(e: Element, options: Options) u32 {
    const last: u32 = if (options.tailoring == null) 1 else 2;
    const upper_first = options.case_first == .upper;
    return switch (e.cased()) {
        .mixed => 1,
        .upper => if (upper_first) 0 else last,
        .lower, .of_weight => if (upper_first) last else 0,
    };
}

/// The levels `options` compare at, in order; the identical level apart.
fn levels(options: Options) std.EnumSet(Level) {
    var set: std.EnumSet(Level) = .initOne(.primary);
    const strength = @backingInt(options.strength);
    if (strength >= @backingInt(Strength.secondary)) set.insert(.secondary);
    if (options.case_level) set.insert(.case);
    if (strength >= @backingInt(Strength.tertiary)) set.insert(.tertiary);
    const apart = options.alternate == .shifted or (if (options.tailoring) |t| t.quaternary else false);
    if (strength >= @backingInt(Strength.quaternary) and apart) set.insert(.quaternary);
    return set;
}

/// How `a` sorts against `b`.
pub fn compare(a: []const u8, b: []const u8, options: Options) std.math.Order {
    // The same bytes weigh the same at every level.
    const shared = std.mem.findDiff(u8, a, b) orelse return .eq;
    // Weighed from the end, what they share is not at one place in both.
    const start = if (options.backwards) 0 else lastOpening(a[0..shared], options.tailoring);
    const rest_a = a[start..];
    const rest_b = b[start..];
    const set = levels(options);
    inline for (comptime std.enums.values(Level)) |level| if (set.contains(level)) {
        const order = compareAt(level, rest_a, rest_b, options);
        if (order != .eq) return order;
    };
    if (options.strength != .identical) return .eq;
    var x: normalize.Iterator(.nfd) = .init(rest_a);
    var y: normalize.Iterator(.nfd) = .init(rest_b);
    while (true) {
        const p = x.next();
        const q = y.next();
        if (p == null or q == null) return std.math.order(@intFromBool(p != null), @intFromBool(q != null));
        if (p.? != q.?) return std.math.order(p.?, q.?);
    }
}

/// Where two texts that both begin with `shared` can be read from: its last
/// byte that `opens`, or its start. What lies before weighs the same in
/// both, at every level.
fn lastOpening(shared: []const u8, tailoring: ?*const Tailoring) usize {
    var at = shared.len;
    while (at > 0) {
        at -= 1;
        if (opens(shared[at], tailoring)) return at;
    }
    return 0;
}

/// Whether a text's elements up to `byte`, and those from it on, are what
/// they would be were it cut in two there: an ASCII letter that begins no
/// contraction. It is a starter that ends any sequence before it, so
/// neither decoding nor normalizing crosses the cut. No contraction holds
/// ASCII past its first code point (the suite asks the table), and a letter
/// ends a number. Its one element has a primary and is not variable, so
/// `.shifted` weighs it, and what follows, without looking before it. A letter
/// that a tailored sequence holds anywhere is none of these.
fn opens(byte: u8, tailoring: ?*const Tailoring) bool {
    if (!std.ascii.isAlphabetic(byte)) return false;
    if (tailoring) |t| if (t.ascii.isSet(byte)) return false;
    if (startsContraction(tables.collation.get(byte))) return false;
    const element = rootElement(byte) orelse return false;
    return !element.variable and element.primary != 0;
}

fn compareAt(comptime level: Level, a: []const u8, b: []const u8, options: Options) std.math.Order {
    if (level == .secondary and options.backwards) return compareBackwards(a, b, options);
    var x: Weights(level) = .init(a, options);
    var y: Weights(level) = .init(b, options);
    while (true) {
        const p = x.next();
        const q = y.next();
        if (p == null or q == null) return std.math.order(@intFromBool(p != null), @intFromBool(q != null));
        if (p.? != q.?) return std.math.order(p.?, q.?);
    }
}

/// `compareAt` the secondary level from the end of the texts: of two weights
/// that differ the later decides, and of texts alike as far as the shorter
/// goes the longer is greater. So the longer is read from where as many
/// weights are left in both.
fn compareBackwards(a: []const u8, b: []const u8, options: Options) std.math.Order {
    const Accents = Weights(.secondary);
    var x: Accents = .init(a, options);
    var y: Accents = .init(b, options);
    const m = x.count();
    const n = y.count();
    if (m > n) x.skip(m - n) else y.skip(n - m);
    var order = std.math.order(m, n);
    while (x.next()) |p| {
        const q = y.next() orelse aegis.assert.never("as many weights are left in both");
        if (p != q) order = std.math.order(p, q);
    }
    return order;
}

/// Writes the sort key of `text`: bytes that compare (as `std.mem.order`
/// does) as `compare` orders their texts under the same options. Each
/// level's weights in turn, a separator lower than any weight between
/// levels; the identical level is the text's NFD in UTF-8.
///
/// Keys compare only with keys made under the same options. A character's
/// share is five bytes for most letters at `.tertiary`, and seven under a
/// tailoring, with four more for an accent a rule places and three for a case.
pub fn sortKey(w: *Writer, text: []const u8, options: Options) Writer.Error!void {
    const set = levels(options);
    // A level of weights of two bytes or more ends with two zero bytes, one
    // of single bytes with one; the first has none before it.
    var separator: []const u8 = "";
    inline for (comptime std.enums.values(Level)) |level| if (set.contains(level)) {
        try w.writeAll(separator);
        separator = switch (level) {
            .primary, .secondary, .quaternary => "\x00\x00",
            .case, .tertiary => "\x00",
        };
        var weights: Weights(level) = .init(text, options);
        if (level == .secondary and options.backwards) {
            try writeBackwards(w, &weights, weights.count());
        } else while (weights.next()) |weight| try writeWeight(w, level, weight, options);
    };
    if (options.strength != .identical) return;
    try w.writeAll(separator);
    try normalize.write(w, .nfd, text);
}

/// Writes one weight of `level`: its high half, and its low half where it may
/// have one, so that a key says by itself which follows.
///
/// Of the primary weights a number's has one, and its high half says so. A
/// tailoring gives one to any, and then every primary weight has both. At the
/// secondary and tertiary levels a tailoring's place comes behind a mark
/// greater than any high half there (the root's are below 0x200 and 0x20, the
/// case's bits below 0x60), so it sorts after the same weight without one,
/// whatever follows that.
fn writeWeight(w: *Writer, comptime level: Level, weight: u32, options: Options) Writer.Error!void {
    if (level == .case) return w.writeByte(@intCast(weight));
    const high: u16 = @intCast(weight >> 16);
    const place: u16 = @truncate(weight);
    if (level == .tertiary) try w.writeByte(@intCast(high)) else try w.writeInt(u16, high, .big);
    const follows = switch (level) {
        .primary, .quaternary => options.tailoring != null or (options.numeric and high == number_primary >> 16),
        .secondary, .tertiary => place != 0,
        .case => false,
    };
    if (!follows) return;
    if (level == .secondary) try w.writeAll("\xff\xff");
    if (level == .tertiary) try w.writeByte(0xff);
    try w.writeInt(u16, place, .big);
}

/// The weights `writeBackwards` holds at once.
const reversed_at_once = 64;

/// Writes the next `count` weights of `from` the last first. More than it
/// holds are written by halves, the second first, each read again from where
/// it starts: the text is read once for every doubling of its length, and the
/// calls go no deeper than that.
fn writeBackwards(w: *Writer, from: *const Weights(.secondary), count: usize) Writer.Error!void {
    var weights = from.*;
    if (count > reversed_at_once) {
        const half = count / 2;
        weights.skip(half);
        try writeBackwards(w, &weights, count - half);
        return writeBackwards(w, from, half);
    }
    var held: [reversed_at_once]u32 = undefined;
    for (held[0..count]) |*h| h.* = weights.next() orelse aegis.assert.never("the weights written were counted");
    var left = count;
    while (left > 0) {
        left -= 1;
        try writeWeight(w, .secondary, held[left], from.options);
    }
}

/// The first part of `text` that is `needle` at the strength of `options`, or
/// null; `matches` gives them all, and says what is one.
pub fn find(text: []const u8, needle: []const u8, options: Options) ?Span {
    var it = matches(text, needle, options);
    return it.next();
}

/// The parts of `text` that are `needle` at the strength of `options`, from
/// the first on, none across another: at `.primary` without regard to case or
/// accents, at `.secondary` to case alone.
///
/// A match is whole grapheme clusters, whose collation elements at the levels
/// asked for are the needle's one by one. So "ss" is found in "ß" and not in
/// a half of it, and with a tailoring "n" is not found in a Spanish "ñ".
/// What has no weight there is passed over within a match (a soft hyphen, and
/// spaces and punctuation under `.shifted`), and no match begins or ends with
/// it; a needle of nothing else, or an empty one, is found nowhere. Each
/// cluster is weighed alone, so a letter is found inside a contraction of
/// several clusters ("c" in a Slovak "ch", a Thai consonant after its vowel).
/// `.identical` asks for canonical equivalence and passes over nothing.
/// `numeric` and `backwards` say how texts sort, and have no part here.
///
/// The time is that of `text` once where few places begin as the needle does,
/// and at worst its length times the needle's.
pub fn matches(text: []const u8, needle: []const u8, options: Options) Matches {
    return .{ .text = text, .needle = needle, .options = options };
}

/// What `matches` gives; `next` is the next match, or null after the last.
pub const Matches = struct {
    text: []const u8,
    needle: []const u8,
    options: Options,
    /// Private: where the next match is looked for, always between clusters.
    at: usize = 0,

    pub fn next(m: *Matches) ?Span {
        var wanted: Keys = .init(m.needle, m.options);
        const first = wanted.next() orelse return null;
        while (m.at < m.text.len) {
            const start = m.at;
            var here: Keys = .init(m.text[start..], m.options);
            const key = here.next() orelse return null;
            // The clusters before the first with a weight begin no match.
            m.at = start + here.end;
            if (!std.mem.eql(u32, &key, &first)) continue;
            const end = follows(here, wanted) orelse continue;
            m.at = start + end;
            return .fromRaw(start + here.start, start + end);
        }
        return null;
    }

    /// Whether `text` goes on as `needle` does, each read up to where they
    /// have agreed, and to the end of a cluster: where that is, or null.
    fn follows(text: Keys, needle: Keys) ?usize {
        var t = text;
        var n = needle;
        while (n.next()) |want| {
            const have = t.next() orelse return null;
            if (!std.mem.eql(u32, &have, &want)) return null;
        }
        return if (t.inCluster() == null) t.end else null;
    }
};

/// The weights of a collation element at every level, 0 at those not asked
/// for; under `.identical` a code point of the NFD.
const Key = [std.enums.values(Level).len]u32;

/// The keys of a text that are not all 0, each cluster weighed alone.
const Keys = struct {
    clusters: grapheme.Iterator(.{}),
    options: Options,
    set: std.EnumSet(Level),
    /// The cluster the last key is of.
    start: usize = 0,
    end: usize = 0,
    source: Source = .none,
    after_variable: bool = false,

    const Source = union(enum) { none, elements: Elements, code_points: normalize.Iterator(.nfd) };

    fn init(text: []const u8, options: Options) Keys {
        var o = options;
        o.numeric = false;
        return .{ .clusters = .init(text), .options = o, .set = levels(o) };
    }

    fn next(k: *Keys) ?Key {
        while (true) {
            if (k.inCluster()) |key| return key;
            const cluster = k.clusters.next() orelse return null;
            k.start = k.end;
            k.end += cluster.len;
            k.source = if (k.options.strength == .identical) .{ .code_points = .init(cluster) } else .{ .elements = .init(cluster, k.options) };
        }
    }

    /// The next key of the cluster being read, or null at its end.
    fn inCluster(k: *Keys) ?Key {
        var key: Key = @splat(0);
        switch (k.source) {
            .none => return null,
            .code_points => |*it| {
                // No code point is 0 here: U+0000 is found as any other.
                key[0] = 1 + @as(u32, it.next() orelse return null);
                return key;
            },
            .elements => |*it| while (it.next()) |e| {
                inline for (comptime std.enums.values(Level), &key) |level, *weight| {
                    if (k.set.contains(level)) weight.* = weigh(level, e, k.options, &k.after_variable);
                }
                if (!std.mem.allEqual(u32, &key, 0)) return key;
            },
        }
        return null;
    }
};

/// A decimal digit's value: a General_Category Nd code point whose one
/// element weighs as a digit does.
fn digitValue(cp: u21) ?u8 {
    if (properties.generalCategory(cp) != .decimal_number) return null;
    const primary = (rootElement(cp) orelse return null).primary;
    if (primary < zero_primary or primary > zero_primary + (9 << 16)) return null;
    return @intCast((primary - zero_primary) >> 16);
}

/// The value of the contraction `starter` and `rest` make, if there is one.
fn suffix(starter: u21, rest: []const u21) ?u32 {
    const starters = &tables.contraction_starters;
    var low: usize = 0;
    var high: usize = starters.len;
    while (low < high) {
        const mid = (low + high) / 2;
        if (starters[mid][0] < starter) low = mid + 1 else high = mid;
    }
    if (low == starters.len or starters[low][0] != starter) return null;
    const list = tables.contractions[starters[low][1]..][0..starters[low][2]];
    for (list) |c| if (c[1] == rest.len and std.mem.eql(u21, c[0][0..c[1]], rest)) return c[2];
    return null;
}

fn unifiedIdeograph(cp: u21) bool {
    const ranges = &tables.unified_ideographs;
    var low: usize = 0;
    var high: usize = ranges.len;
    while (low < high) {
        const mid = (low + high) / 2;
        if (ranges[mid][1] < cp) low = mid + 1 else high = mid;
    }
    return low < ranges.len and ranges[low][0] <= cp;
}
