//! Case mapping and case folding (the Unicode Standard, chapter 3.13):
//! lowercase, uppercase, titlecase and folding of Unicode 18.0.0, full
//! mappings included (`ß` uppercases to `SS`), with the contexts of
//! SpecialCasing.txt: Final_Sigma always, and the Lithuanian and Turkic
//! (Turkish, Azerbaijani) tailorings when `Options.language` asks for them,
//! as it does the Dutch and Armenian ones of CLDR and ICU.
//!
//! Nothing here allocates. `Iterator` yields the mapped code points;
//! `write` writes them as UTF-8; the simple mappings are one lookup each;
//! `equal` is each of the caseless matches the chapter defines.
//! Ill-formed UTF-8 reads as U+FFFD, as everywhere in xenoglyph.
const std = @import("std");
const aegis = @import("aegis");
const classes = @import("classes.zig");
const data = @import("data.zig");
const utf8 = @import("utf8.zig");
const normalize = @import("normalize.zig");
const canonical = @import("canonical.zig");
const word = @import("word.zig");
const properties = @import("properties.zig");

const tables = data.casing;

pub const Mapping = enum {
    lower,
    upper,
    /// The first cased letter of each word (UAX #29 word boundaries) to
    /// titlecase, everything else to lowercase, but for a dot above that
    /// letter where the language has a rule for it: it is mapped with it.
    title,
    /// Full case folding (CaseFolding.txt C and F), for caseless matching.
    fold,
};

/// The language tailorings of SpecialCasing.txt, and two that CLDR and ICU
/// have beside them, for Dutch and Armenian.
pub const Language = enum {
    none,
    /// Turkish and Azerbaijani: dotted and dotless i (`I` lowercases to `ı`,
    /// `i` uppercases to `İ`), and folding to match.
    turkic,
    /// Lithuanian: a dot above kept on a lowercase i that carries an
    /// accent, and removed in uppercase.
    lithuanian,
    /// Dutch: `ij` at the start of a word is one letter in titlecase, `IJ`
    /// (`IJsland`), as CLDR's transform nl-Title has it, and so with an acute
    /// on both, `ÍJ́`, as ICU has it beside that.
    dutch,
    /// Armenian: `և` uppercases to `ԵՎ` and titlecases to `Եվ`, as Armenia
    /// writes it and ICU maps it for `hy`, where SpecialCasing.txt has `ԵՒ`
    /// and `Եւ` for every language.
    armenian,
};

pub const Options = struct {
    language: Language = .none,
};

fn record(cp: u21) classes.Case {
    if (cp > 0x10ffff) return .{};
    return @bitCast(tables.records[tables.table.get(cp)]);
}

/// Soft_Dotted (PropList.txt): a letter whose dot an accent above it takes
/// the place of, as `i` and `j`.
pub fn softDotted(cp: u21) bool {
    return record(cp).soft_dotted;
}

fn shifted(cp: u21, delta: i24) u21 {
    return aegis.int.narrow(u21, @as(i32, cp) + delta) orelse aegis.assert.never("a case mapping gives a code point");
}

/// The simple lowercase mapping (UnicodeData.txt).
pub fn simpleLower(cp: u21) u21 {
    return shifted(cp, record(cp).lower);
}

/// The simple uppercase mapping.
pub fn simpleUpper(cp: u21) u21 {
    return shifted(cp, record(cp).upper);
}

/// The simple titlecase mapping.
pub fn simpleTitle(cp: u21) u21 {
    return shifted(cp, record(cp).title);
}

/// Simple case folding (CaseFolding.txt C and S).
pub fn simpleFold(cp: u21) u21 {
    return shifted(cp, record(cp).fold);
}

/// Every code point that simple case folding takes to the same one as `cp`, `cp` among them,
/// sorted: what a case-insensitive class closes under. Empty where `cp` folds with no other.
pub fn simpleFoldOrbit(cp: u21) []const u21 {
    const keyed = &data.ranges.orbit_of;
    const at = firstAtOrAfter(cp);
    if (at == keyed.len or keyed[at][0] != cp) return &.{};
    return data.ranges.orbits[keyed[at][1]];
}

/// The least code point at or after `cp` whose simple folding orbit holds another, or null past
/// the last: so a class closes under folding by stepping from one to the next, not through every
/// code point of its ranges.
pub fn nextFolding(cp: u21) ?u21 {
    const at = firstAtOrAfter(cp);
    return if (at == data.ranges.orbit_of.len) null else data.ranges.orbit_of[at][0];
}

/// The index in `orbit_of` of the first code point at or after `cp`.
fn firstAtOrAfter(cp: u21) usize {
    const keyed = &data.ranges.orbit_of;
    var low: usize = 0;
    var high: usize = keyed.len;
    while (low < high) {
        const mid = low + (high - low) / 2;
        if (keyed[mid][0] < cp) low = mid + 1 else high = mid;
    }
    return low;
}

/// The full mapping of a code point whose record says it has one, or null
/// where it has none for `mapping` and the simple one applies.
fn special(cp: u21, mapping: Mapping) ?[]const u21 {
    const list = &tables.special_code_points;
    var low: usize = 0;
    var high: usize = list.len;
    while (low < high) {
        const mid = low + (high - low) / 2;
        if (list[mid] < cp) low = mid + 1 else high = mid;
    }
    if (low == list.len or list[low] != cp) return null;
    const s: classes.Special = @bitCast(tables.specials[low]);
    const m = switch (mapping) {
        .lower => s.lower,
        .upper => s.upper,
        .title => s.title,
        .fold => s.fold,
    };
    if (m.len == 0) return null;
    return tables.pool[m.start..][0..m.len];
}

/// The full case folding of `cp`, whose record is `r` (CaseFolding.txt C
/// and F, and T for Turkic), in `buffer` or the special list. Folding reads
/// no context.
fn folded(cp: u21, r: classes.Case, language: Language, buffer: *[3]u21) []const u21 {
    if (language == .turkic) switch (cp) {
        'I' => buffer[0] = 0x131,
        0x130 => buffer[0] = 'i',
        else => {},
    };
    if (language == .turkic and (cp == 'I' or cp == 0x130)) return buffer[0..1];
    if (r.special) if (special(cp, .fold)) |full| return full;
    buffer[0] = shifted(cp, r.fold);
    return buffer[0..1];
}

/// What the casing contexts read behind a position, carried forward;
/// folding reads none, and leaves it as it starts.
pub const Behind = struct {
    /// Final_Sigma: a cased letter, then case-ignorables.
    cased: bool = false,
    /// After_Soft_Dotted: a Soft_Dotted character, then no character of
    /// combining class 0 or 230. Kept for Turkic and Lithuanian alone, as
    /// `capital_i`.
    soft_dotted: bool = false,
    /// After_I: an `I`, then no character of combining class 0 or 230.
    capital_i: bool = false,

    fn push(b: *Behind, cp: u21, r: classes.Case, language: Language) void {
        b.cased = if (r.case_ignorable) b.cased or r.cased else r.cased;
        switch (language) {
            .turkic, .lithuanian => {},
            .none, .dutch, .armenian => return,
        }
        const class = normalize.combiningClass(cp);
        if (class == 0 or class == 230) {
            b.soft_dotted = r.soft_dotted;
            b.capital_i = cp == 'I';
        }
    }
};

/// Final_Sigma's second half: no cased letter follows after case-ignorables.
fn casedFollows(bytes: []const u8, from: usize) bool {
    var it: utf8.Iterator = .{ .bytes = bytes, .index = from };
    while (it.next()) |cp| {
        const r = record(cp);
        if (r.cased) return true;
        if (!r.case_ignorable) return false;
    }
    return false;
}

/// More_Above: a character of combining class 230 follows, with none of
/// class 0 or 230 between.
fn moreAbove(bytes: []const u8, from: usize) bool {
    var it: utf8.Iterator = .{ .bytes = bytes, .index = from };
    while (it.next()) |cp| switch (normalize.combiningClass(cp)) {
        230 => return true,
        0 => return false,
        else => {},
    };
    return false;
}

/// Before_Dot: U+0307 follows, with none of class 0 or 230 between.
fn beforeDot(bytes: []const u8, from: usize) bool {
    var it: utf8.Iterator = .{ .bytes = bytes, .index = from };
    while (it.next()) |cp| {
        if (cp == 0x307) return true;
        const class = normalize.combiningClass(cp);
        if (class == 0 or class == 230) return false;
    }
    return false;
}

/// Where the j of a Dutch `ij` starts, whose i is `cp` and ends at `from`, or
/// null: an acute is on both letters or on neither, and no other mark on the j,
/// a mark being what the word rules attach to a letter (Word_Break Extend).
fn dutchJ(bytes: []const u8, cp: u21, from: usize) ?usize {
    const acute = 0x301;
    var it: utf8.Iterator = .{ .bytes = bytes, .index = from };
    var accented = switch (cp) {
        'i', 'I' => false,
        0xed, 0xcd => true,
        else => return null,
    };
    var at = it.index;
    var next = it.next() orelse return null;
    if (!accented and next == acute) {
        accented = true;
        at = it.index;
        next = it.next() orelse return null;
    }
    if (next != 'j' and next != 'J') return null;
    if (accented and it.next() != acute) return null;
    if (it.next()) |after| if (properties.wordBreak(after) == .extend) return null;
    return at;
}

/// The mapped code points of a text, in order.
pub fn Iterator(comptime mapping: Mapping) type {
    return struct {
        const Self = @This();

        bytes: []const u8,
        options: Options,
        /// Private: where the next input code point starts.
        at: usize = 0,
        /// Private: the current code point's mapping, given out in turn.
        out: [3]u21 = undefined,
        len: u8 = 0,
        index: u8 = 0,
        behind: Behind = .{},
        /// Private, titlecase only: where the current word ends, and
        /// whether it has had its cased letter.
        word_end: usize = 0,
        titled: bool = false,
        /// Private, titlecase only: the letter After_Soft_Dotted (Lithuanian)
        /// or After_I (Turkic) reads is the one titlecased, so a dot after it
        /// is mapped as that letter was, not lowercased.
        dot_titled: bool = false,
        /// Private, titlecase only: where the j of a Dutch `ij` starts whose i
        /// was titlecased, or 0, where none can be.
        dutch_j: usize = 0,

        pub fn init(bytes: []const u8, options: Options) Self {
            return .{ .bytes = bytes, .options = options };
        }

        /// The next code point of the mapped text, or null at the end.
        pub fn next(it: *Self) ?u21 {
            while (it.index == it.len) {
                if (it.at >= it.bytes.len) return null;
                const d = utf8.decode(it.bytes[it.at..]);
                const after = it.at + d.len;
                if (mapping == .title and it.at >= it.word_end) {
                    it.word_end = word.boundaryAfter(it.bytes, .fromRaw(it.at)).raw();
                    it.titled = false;
                }
                const r = record(d.code_point);
                it.index = 0;
                it.len = 0;
                if (mapping == .title) {
                    var titled_now = false;
                    if (!it.titled and r.cased) {
                        it.titled = true;
                        titled_now = true;
                        it.map(.title, d.code_point, r, after);
                        if (it.options.language == .dutch) it.dutch_j = dutchJ(it.bytes, d.code_point, after) orelse 0;
                    } else if (it.dutch_j != 0 and it.at == it.dutch_j) {
                        it.map(.title, d.code_point, r, after);
                    } else if (d.code_point == 0x307 and it.dot_titled) {
                        // The dot of a Lithuanian i goes, as in uppercase; that
                        // of a Turkic I stays, since the two are one letter, İ.
                        if (it.options.language == .turkic) it.emit(&.{0x307});
                    } else it.map(.lower, d.code_point, r, after);
                    if (it.options.language != .none) {
                        const class = normalize.combiningClass(d.code_point);
                        if (class == 0 or class == 230) it.dot_titled = titled_now and switch (it.options.language) {
                            .none, .dutch, .armenian => false,
                            .turkic => d.code_point == 'I',
                            .lithuanian => r.soft_dotted,
                        };
                    }
                } else it.map(mapping, d.code_point, r, after);
                if (mapping != .fold) it.behind.push(d.code_point, r, it.options.language);
                it.at = after;
            }
            defer it.index += 1;
            return it.out[it.index];
        }

        fn emit(it: *Self, cps: []const u21) void {
            @memcpy(it.out[0..cps.len], cps);
            it.len = aegis.int.narrow(u8, cps.len) orelse aegis.assert.never("a full mapping is at most three code points");
        }

        fn map(it: *Self, m: Mapping, cp: u21, r: classes.Case, after: usize) void {
            const language = it.options.language;
            switch (m) {
                .lower => {
                    if (language == .lithuanian) switch (cp) {
                        'I', 'J', 0x12e => if (moreAbove(it.bytes, after)) return it.emit(&.{ simpleLower(cp), 0x307 }),
                        0xcc => return it.emit(&.{ 'i', 0x307, 0x300 }),
                        0xcd => return it.emit(&.{ 'i', 0x307, 0x301 }),
                        0x128 => return it.emit(&.{ 'i', 0x307, 0x303 }),
                        else => {},
                    };
                    if (language == .turkic) switch (cp) {
                        0x130 => return it.emit(&.{'i'}),
                        0x307 => if (it.behind.capital_i) return,
                        'I' => if (!beforeDot(it.bytes, after)) return it.emit(&.{0x131}),
                        else => {},
                    };
                    if (cp == 0x3a3) {
                        const final = it.behind.cased and !casedFollows(it.bytes, after);
                        return it.emit(&.{if (final) 0x3c2 else 0x3c3});
                    }
                },
                .upper, .title => {
                    if (language == .lithuanian and cp == 0x307 and it.behind.soft_dotted) return;
                    if (language == .turkic and cp == 'i') return it.emit(&.{0x130});
                    if (language == .armenian and cp == 0x587) return it.emit(&.{ 0x535, if (m == .upper) 0x54e else 0x57e });
                },
                .fold => {
                    var buffer: [3]u21 = undefined;
                    return it.emit(folded(cp, r, language, &buffer));
                },
            }
            if (r.special) if (special(cp, m)) |full| return it.emit(full);
            it.emit(&.{shifted(cp, switch (m) {
                .lower => r.lower,
                .upper => r.upper,
                .title => r.title,
                .fold => r.fold,
            })});
        }
    };
}

/// `text` mapped, written as UTF-8.
pub fn write(w: *std.Io.Writer, comptime mapping: Mapping, text: []const u8, options: Options) std.Io.Writer.Error!void {
    var it: Iterator(mapping) = .init(text, options);
    try utf8.encode(w, &it);
}

/// The caseless matches of the Unicode Standard, chapter 3.13. Each is
/// equality after a transform; toCasefold is full case folding.
pub const Match = enum {
    /// D144, default caseless match: toCasefold(X). Does not normalize, so
    /// canonically equivalent texts can differ.
    default,
    /// D145, canonical caseless match: NFD(toCasefold(NFD(X))).
    canonical,
    /// D147, identifier caseless match: toNFKC_Casefold(NFD(X)), which also
    /// ignores Default_Ignorable_Code_Point. NFKC_Casefold has no language
    /// tailoring, so `Options.language` does not change it.
    identifier,
};

/// Whether `a` and `b` match caselessly by `match`. `options.language`
/// tailors the folding of `.default` and `.canonical` (Turkic dotted and
/// dotless i).
pub fn equal(comptime match: Match, a: []const u8, b: []const u8, options: Options) bool {
    if (std.mem.eql(u8, a, b)) return true;
    var x = matcher(match, a, options);
    var y = matcher(match, b, options);
    while (true) {
        const p = x.next();
        if (p != y.next()) return false;
        if (p == null) return true;
    }
}

/// The transformed text a match compares, one code point at a time.
fn Matcher(comptime match: Match) type {
    return switch (match) {
        .default => Iterator(.fold),
        .canonical, .identifier => canonical.Canonical(Mapped(match), false),
    };
}

fn matcher(comptime match: Match, text: []const u8, options: Options) Matcher(match) {
    return switch (match) {
        .default => .init(text, options),
        .canonical, .identifier => .{ .source = .{ .bytes = text, .language = options.language } },
    };
}

/// A text's canonical decomposition, each code point of it mapped (folded
/// then decomposed for `.canonical`, NFKC_Casefold decomposed for
/// `.identifier`), for the canonical ordering after it to put in NFD.
///
/// The definitions order the decomposition (the inner NFD) before mapping
/// it. That ordering changes nothing a later ordering would not, since a
/// non-starter maps to non-starters of its own class or to nothing, with one
/// kind of exception: a non-starter that maps to starters (U+0345, the iota
/// subscript, to U+03B9). Those are all of the highest combining class, 240,
/// and map alike, so the inner NFD puts them last in their run; they are
/// held here and given out where the run ends. The suite checks both facts
/// for every code point. So one ordering does the work of two, and a long
/// run costs a reading for each combining class in it, as normalizing does.
fn Mapped(comptime match: Match) type {
    return struct {
        const Self = @This();

        bytes: []const u8,
        language: Language,
        /// Private: where the next code point of the text starts.
        at: usize = 0,
        /// Private: the current code point's canonical decomposition, and
        /// the next code point of it to map.
        raw: Queue = .{},
        /// Private: the mapping being given out.
        out: Queue = .{},
        /// Private: what the held non-starters map to, and how many are
        /// held until their run ends.
        held: [18]u21 = undefined,
        held_len: u8 = 0,
        held_count: usize = 0,

        pub const Position = struct {
            at: Self,
        };

        pub fn position(s: *const Self) Position {
            return .{ .at = s.* };
        }

        /// The position of the code point `next` gave last: still in `out`,
        /// one place back.
        pub fn lastPosition(s: *const Self) Position {
            var p = s.position();
            p.at.out.at -= 1;
            return p;
        }

        pub fn seek(s: *Self, p: Position) void {
            s.* = p.at;
        }

        pub fn next(s: *Self) ?u21 {
            while (s.out.done()) {
                if (s.raw.done()) {
                    if (s.at >= s.bytes.len) {
                        if (s.held_count == 0) return null;
                        s.release();
                        continue;
                    }
                    const d = utf8.decode(s.bytes[s.at..]);
                    s.at += d.len;
                    s.raw.give(normalize.decompose(d.code_point, .nfd, &s.raw.items).len);
                }
                const cp = s.raw.peek();
                const class = normalize.combiningClass(cp);
                // A starter ends the run: what was held goes before it.
                if (class == 0 and s.held_count > 0) {
                    s.release();
                    continue;
                }
                _ = s.raw.take();
                const image = s.map(cp);
                s.out.give(image.len);
                if (class != 0) for (image) |m| if (normalize.combiningClass(m) != class) {
                    s.hold(image);
                    break;
                };
            }
            return s.out.take();
        }

        /// `cp` mapped and decomposed, in `out`.
        fn map(s: *Self, cp: u21) []const u21 {
            switch (match) {
                .canonical => {
                    var buffer: [3]u21 = undefined;
                    var len: usize = 0;
                    for (folded(cp, record(cp), s.language, &buffer)) |f| {
                        var decomposed: [18]u21 = undefined;
                        const d = normalize.decompose(f, .nfd, &decomposed);
                        @memcpy(s.out.items[len..][0..d.len], d);
                        len += d.len;
                    }
                    return s.out.items[0..len];
                },
                .identifier => return normalize.decompose(cp, .nfkc_casefold, &s.out.items),
                .default => comptime unreachable, // unreachable: `.default` reads no decomposition
            }
        }

        /// Holds a non-starter's mapping, `image`, in `out`, until its run ends.
        fn hold(s: *Self, image: []const u21) void {
            if (s.held_count == 0) {
                @memcpy(s.held[0..image.len], image);
                s.held_len = length(image.len);
            } else aegis.assert.invariant(std.mem.eql(u21, s.held[0..s.held_len], image), "the non-starters held map alike");
            s.held_count += 1;
            s.out.give(0);
        }

        fn release(s: *Self) void {
            @memcpy(s.out.items[0..s.held_len], s.held[0..s.held_len]);
            s.out.give(s.held_len);
            s.held_count -= 1;
        }

        fn length(n: usize) u8 {
            return aegis.int.narrow(u8, n) orelse aegis.assert.never("a mapping is at most 18 code points");
        }
    };
}

/// A decomposition or a mapping, at most 18 code points, given out one at a
/// time: each with its own place, so one is never read at the other's.
pub const Queue = struct {
    /// What it gives out, written from the start before `give`.
    items: [18]u21 = undefined,
    len: u8 = 0,
    at: u8 = 0,

    /// Whether everything it holds was given out.
    fn done(q: *const Queue) bool {
        return q.at == q.len;
    }

    /// Gives out the first `n` items, from the first.
    fn give(q: *Queue, n: usize) void {
        q.len = aegis.int.narrow(u8, n) orelse aegis.assert.never("a mapping is at most 18 code points");
        q.at = 0;
    }

    /// The next item, still to give out.
    fn peek(q: *const Queue) u21 {
        return q.items[q.at];
    }

    /// The next item, given out.
    fn take(q: *Queue) u21 {
        defer q.at += 1;
        return q.items[q.at];
    }
};

fn expectMapped(comptime mapping: Mapping, input: []const u8, want: []const u8, options: Options) !void {
    var out: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out);
    try write(&w, mapping, input, options);
    try std.testing.expectEqualStrings(want, w.buffered());
}

test "mappings" {
    try expectMapped(.upper, "straße", "STRASSE", .{});
    try expectMapped(.lower, "ΟΔΟΣ ΟΔΟΣ.", "οδος οδος.", .{});
    try expectMapped(.lower, "Σ", "σ", .{});
    try expectMapped(.title, "hello wORLD, 'quoted' ǆemal", "Hello World, 'Quoted' ǅemal", .{});
    try expectMapped(.fold, "Straße", "strasse", .{});
    try expectMapped(.upper, "istanbul", "İSTANBUL", .{ .language = .turkic });
    try expectMapped(.lower, "I\u{307}", "i", .{ .language = .turkic });
    try expectMapped(.lower, "DIYARBAKIR", "dıyarbakır", .{ .language = .turkic });
    try expectMapped(.lower, "\u{cc}", "i\u{307}\u{300}", .{ .language = .lithuanian });
    try std.testing.expect(equal(.default, "Maße", "MASSE", .{}));
    try std.testing.expectEqual('a', simpleLower('A'));
    try std.testing.expectEqual(0x1c5, simpleTitle(0x1c6));
}

test "Dutch ij and Armenian ew" {
    const nl: Options = .{ .language = .dutch };
    try expectMapped(.title, "ijsland en ijmuiden", "IJsland En IJmuiden", nl);
    try expectMapped(.title, "IJSLAND", "IJsland", nl);
    try expectMapped(.title, "ijsland", "Ijsland", .{});
    // Not inside a word, nor another letter after the i.
    try expectMapped(.title, "bijou i j", "Bijou I J", nl);
    // The acute on both, in either form, or on neither.
    try expectMapped(.title, "\u{ed}j\u{301}s", "\u{cd}J\u{301}s", nl);
    try expectMapped(.title, "i\u{301}j\u{301}s", "I\u{301}J\u{301}s", nl);
    try expectMapped(.title, "\u{ed}js", "\u{cd}js", nl);
    try expectMapped(.title, "ij\u{301}s", "Ij\u{301}s", nl);
    // Nor another mark on the j, one of combining class 0 too.
    try expectMapped(.title, "ij\u{308}s", "Ij\u{308}s", nl);
    try expectMapped(.title, "ij\u{20dd}s", "Ij\u{20dd}s", nl);
    try expectMapped(.title, "ij", "IJ", nl);
    try expectMapped(.title, "i", "I", nl);
    // The other mappings are the root's.
    try expectMapped(.upper, "ijs", "IJS", nl);
    try expectMapped(.lower, "IJs", "ijs", nl);
    const hy: Options = .{ .language = .armenian };
    try expectMapped(.upper, "\u{587}", "\u{535}\u{54e}", hy);
    try expectMapped(.title, "\u{587}", "\u{535}\u{57e}", hy);
    // SpecialCasing.txt's own.
    try expectMapped(.upper, "\u{587}", "\u{535}\u{552}", .{});
    try expectMapped(.title, "\u{587}", "\u{535}\u{582}", .{});
}

test "every conditional mapping of SpecialCasing.txt in its context" {
    // Final_Sigma: after a cased letter and case-ignorables, before none.
    try expectMapped(.lower, "\u{391}\u{3a3}", "\u{3b1}\u{3c2}", .{});
    try expectMapped(.lower, "\u{391}.\u{3a3}", "\u{3b1}.\u{3c2}", .{});
    try expectMapped(.lower, "\u{391}\u{3a3}\u{391}", "\u{3b1}\u{3c3}\u{3b1}", .{});
    try expectMapped(.lower, "\u{391}\u{3a3}.\u{391}", "\u{3b1}\u{3c3}.\u{3b1}", .{});
    try expectMapped(.lower, " \u{3a3} ", " \u{3c3} ", .{});
    // Lithuanian: More_Above keeps the dot; After_Soft_Dotted drops it.
    const lt: Options = .{ .language = .lithuanian };
    try expectMapped(.lower, "I\u{301}", "i\u{307}\u{301}", lt);
    try expectMapped(.lower, "J\u{301}", "j\u{307}\u{301}", lt);
    try expectMapped(.lower, "\u{12e}\u{301}", "\u{12f}\u{307}\u{301}", lt);
    try expectMapped(.lower, "I", "i", lt);
    try expectMapped(.lower, "\u{cd}\u{128}", "i\u{307}\u{301}i\u{307}\u{303}", lt);
    try expectMapped(.upper, "i\u{307}", "I", lt);
    try expectMapped(.upper, "i\u{323}\u{307}", "I\u{323}", lt);
    try expectMapped(.title, "i\u{307}x", "Ix", lt);
    try expectMapped(.upper, "i\u{307}", "I\u{307}", .{});
    // Turkic: dotted and dotless i.
    const tr: Options = .{ .language = .turkic };
    try expectMapped(.lower, "\u{130}", "i", tr);
    try expectMapped(.lower, "I\u{323}\u{307}", "i\u{323}", tr);
    try expectMapped(.lower, "I", "\u{131}", tr);
    try expectMapped(.upper, "i", "\u{130}", tr);
    try expectMapped(.title, "ilk", "\u{130}lk", tr);
    // The I titlecased keeps its dot; one lowercased after it does not.
    try expectMapped(.title, "\u{130}stanbul", "\u{130}stanbul", tr);
    try expectMapped(.title, "I\u{307}stanbul", "I\u{307}stanbul", tr);
    try expectMapped(.title, "I\u{323}\u{307}x", "I\u{323}\u{307}x", tr);
    try expectMapped(.title, "aI\u{307}", "Ai", tr);
    try expectMapped(.fold, "I\u{130}", "\u{131}i", tr);
    try expectMapped(.lower, "\u{130}", "i\u{307}", .{});
}

test "caseless matches" {
    // Canonically equivalent, so they match from canonical up.
    try std.testing.expect(!equal(.default, "A\u{30a}", "\u{e5}", .{}));
    try std.testing.expect(equal(.canonical, "A\u{30a}", "\u{e5}", .{}));
    try std.testing.expect(equal(.canonical, "\u{212b}", "a\u{30a}", .{}));
    // The iota subscript folds to iota after the marks NFD puts before it.
    try std.testing.expect(equal(.canonical, "\u{3b1}\u{345}\u{313}", "\u{1f00}\u{3b9}", .{}));
    // Compatibility characters: a sign and a squared unit.
    try std.testing.expect(!equal(.canonical, "\u{2122}", "tm", .{}));
    try std.testing.expect(equal(.identifier, "\u{2122}", "tm", .{}));
    try std.testing.expect(equal(.identifier, "\u{3392}", "mhz", .{}));
    // Identifier: default ignorables are ignored too.
    try std.testing.expect(!equal(.canonical, "pa\u{ad}ss", "PASS", .{}));
    try std.testing.expect(equal(.identifier, "pa\u{ad}ss", "PASS", .{}));
    try std.testing.expect(equal(.identifier, "\u{2160}", "i", .{}));
    // What NFKC_Casefold maps a starter to can need ordering with the marks
    // after it, and the iota subscript still folds after the marks before it.
    try std.testing.expect(equal(.identifier, "\u{a8}\u{323}", " \u{323}\u{308}", .{}));
    try std.testing.expect(equal(.identifier, "\u{3b1}\u{345}\u{313}", "\u{1f00}\u{3b9}", .{}));
    try std.testing.expect(!equal(.identifier, "\u{3b1}\u{345}\u{313}", "\u{3b1}\u{1f30}", .{}));
    try std.testing.expect(equal(.canonical, "I", "\u{131}", .{ .language = .turkic }));
}

test "a code point's simple folding orbit holds every code point that folds with it" {
    // K, k and the Kelvin sign fold together; so do S, s and the long s.
    try std.testing.expectEqualSlices(u21, &.{ 'K', 'k', 0x212a }, simpleFoldOrbit('k'));
    try std.testing.expectEqualSlices(u21, &.{ 'K', 'k', 0x212a }, simpleFoldOrbit(0x212a));
    try std.testing.expectEqualSlices(u21, &.{ 'S', 's', 0x17f }, simpleFoldOrbit('S'));
    try std.testing.expectEqual(@as(usize, 0), simpleFoldOrbit('1').len);
    // Every member of every orbit folds to one code point.
    for (data.ranges.orbits) |orbit| for (orbit) |cp| try std.testing.expectEqual(simpleFold(orbit[0]), simpleFold(cp));
}

test "stepping by nextFolding visits exactly the code points with an orbit, in order" {
    try std.testing.expectEqual(@as(?u21, 'A'), nextFolding(0));
    try std.testing.expectEqual(@as(?u21, 'K'), nextFolding('K'));
    try std.testing.expectEqual(@as(?u21, 'a'), nextFolding('Z' + 1));
    try std.testing.expectEqual(@as(?u21, null), nextFolding(0x10ffff));
    var visited: usize = 0;
    var next = nextFolding(0);
    var last: ?u21 = null;
    while (next) |cp| : (next = if (cp == 0x10ffff) null else nextFolding(cp + 1)) {
        if (last) |l| try std.testing.expect(cp > l);
        try std.testing.expect(simpleFoldOrbit(cp).len > 1);
        last = cp;
        visited += 1;
    }
    var expected: usize = 0;
    for (data.ranges.orbits) |orbit| expected += orbit.len;
    try std.testing.expectEqual(expected, visited);
}
