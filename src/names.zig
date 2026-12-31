//! Character names (Unicode Standard §4.8): the name of a code point, and the code point of a
//! name or an alias.
//!
//! The names of Hangul syllables and of numbered ideographs are made by the standard's rules
//! (NR1 and NR2). The others are words, each stored once: a name is read by joining its words, and
//! found by the hash of its folded form (`naming.fold`), after which the names of one bucket are
//! read and compared. `of` links the words, `find` the buckets too, and nothing else reads either.
const std = @import("std");
const aegis = @import("aegis");
const data = @import("data.zig").names;
const naming = @import("naming.zig");
const properties = @import("properties.zig");

/// The longest name or alias, in bytes.
pub const max_len = naming.max_len;
/// Room for any name.
pub const Buffer = [max_len]u8;
/// Another name of a code point, and what it is for.
pub const Alias = naming.Alias;
/// What NameAliases.txt says an alias is for.
pub const Kind = naming.Kind;

/// The name of `cp`, written in `buffer`. Null for a code point with no name: a control character,
/// which has `aliases`, a surrogate, one for private use, or one not assigned.
pub fn of(cp: u21, buffer: *Buffer) ?[]const u8 {
    if (cp >= syllables.first and cp <= syllables.last) return syllables.write(cp, buffer);
    if (number(cp)) |i| return read(i, buffer);
    for (data.numbered) |range| if (cp >= range.first and cp <= range.last) {
        var w: std.Io.Writer = .fixed(buffer);
        w.print("{s}{X:0>4}", .{ range.prefix, cp }) catch |err| switch (err) {
            error.WriteFailed => aegis.assert.never("max_len is the length of the longest name"),
        };
        return w.buffered();
    };
    return null;
}

/// The other names of `cp` (NameAliases.txt), most often none: a control character's names, a
/// corrected name, abbreviations.
pub fn aliases(cp: u21) []const Alias {
    const range = std.sort.equalRange(Alias, &data.aliases, cp, struct {
        fn order(want: u21, alias: Alias) std.math.Order {
            return std.math.order(want, alias.code_point);
        }
    }.order);
    return data.aliases[range[0]..range[1]];
}

/// The code point whose name or alias `name` is; null for any other text. Loosely, names compare
/// by UAX #44's LM2: case, white space, underscores and the hyphens within words are ignored, but
/// for the one that tells HANGUL JUNGSEONG O-E from HANGUL JUNGSEONG OE.
pub fn find(name: []const u8, match: properties.NameMatch) ?u21 {
    var room: Buffer = undefined;
    const folded = naming.fold(&room, name) orelse return null;
    const cp = found(folded) orelse return null;
    switch (match) {
        .loose => return cp,
        .exact => {
            var buffer: Buffer = undefined;
            if (of(cp, &buffer)) |text| if (std.mem.eql(u8, text, name)) return cp;
            for (aliases(cp)) |alias| if (std.mem.eql(u8, alias.name, name)) return cp;
            return null;
        },
    }
}

fn found(folded: []const u8) ?u21 {
    const at = naming.bucket(folded);
    for (data.bucket_names[data.bucket_starts[at]..data.bucket_starts[@as(usize, at) + 1]]) |i| {
        if (i < names) {
            var buffer: Buffer = undefined;
            if (foldsTo(read(i, &buffer), folded)) return codePoint(i);
        } else {
            const alias = data.aliases[i - names];
            if (foldsTo(alias.name, folded)) return alias.code_point;
        }
    }
    if (syllables.find(folded)) |cp| return cp;
    return numberedIdeograph(folded);
}

fn foldsTo(name: []const u8, folded: []const u8) bool {
    var room: Buffer = undefined;
    return std.mem.eql(u8, naming.fold(&room, name) orelse return false, folded);
}

/// The ideograph a prefix and its digits name.
fn numberedIdeograph(folded: []const u8) ?u21 {
    for (data.numbered) |range| {
        var room: Buffer = undefined;
        // The prefix ends in a hyphen, which is medial in the whole name.
        const prefix = naming.fold(&room, range.prefix[0 .. range.prefix.len - 1]) orelse continue;
        if (!std.mem.startsWith(u8, folded, prefix)) continue;
        const digits = folded[prefix.len..];
        if (digits.len < 4 or digits.len > 5) continue;
        var cp: u21 = 0;
        for (digits) |c| cp = (cp << 4) | switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            else => break,
        } else if (cp >= range.first and cp <= range.last and (digits.len == 4) == (cp <= 0xffff)) return cp;
    }
    return null;
}

/// How many names are stored.
const names = data.run_names[data.run_names.len - 1];

/// The number of the stored name of `cp`.
fn number(cp: u21) ?usize {
    const run = std.sort.upperBound(u21, &data.run_first, cp, orderCodePoint);
    if (run == 0) return null;
    const i = data.run_names[run - 1] + @as(usize, cp - data.run_first[run - 1]);
    return if (i < data.run_names[run]) i else null;
}

fn orderCodePoint(want: u21, first: u21) std.math.Order {
    return std.math.order(want, first);
}

/// The code point of the stored name `i`, below `names`.
fn codePoint(i: u16) u21 {
    const run = std.sort.upperBound(u16, &data.run_names, i, struct {
        fn order(want: u16, before: u16) std.math.Order {
            return std.math.order(want, before);
        }
    }.order) - 1;
    return data.run_first[run] + (i - data.run_names[run]);
}

/// The stored name `i`, its words joined in `buffer`.
fn read(i: usize, buffer: *Buffer) []const u8 {
    var at: usize = data.offsets[i / data.group];
    for (0..i % data.group) |_| {
        while (data.text[at] != 0) at += if (data.text[at] > data.frequent.len) 2 else 1;
        at += 1;
    }
    var len: usize = 0;
    while (data.text[at] != 0) {
        const byte = data.text[at];
        const word = if (byte <= data.frequent.len) blk: {
            at += 1;
            break :blk data.frequent[byte - 1];
        } else blk: {
            at += 2;
            break :blk ((@as(u16, byte) - 1 - @as(u16, data.frequent.len)) << 8) | data.text[at - 1];
        };
        if (len != 0 and buffer[len - 1] != '-') {
            buffer[len] = ' ';
            len += 1;
        }
        const text = wordText(word);
        @memcpy(buffer[len..][0..text.len], text);
        len += text.len;
    }
    return buffer[0..len];
}

/// The text of a word: the words are in order of length, so its length says where it is.
fn wordText(word: u16) []const u8 {
    var len: usize = data.lengths.len - 1;
    while (data.lengths[len][0] > word) len -= 1;
    const at = data.lengths[len][1] + (@as(usize, word) - data.lengths[len][0]) * len;
    return data.words[at..][0..len];
}

/// The Hangul syllables, named by the short names of their jamo (§3.12, NR1).
const syllables = struct {
    const first = 0xac00;
    const last = 0xd7a3;
    const prefix = "HANGUL SYLLABLE ";
    const folded_prefix = "HANGULSYLLABLE";
    const leading = [_][]const u8{ "G", "GG", "N", "D", "DD", "R", "M", "B", "BB", "S", "SS", "", "J", "JJ", "C", "K", "T", "P", "H" };
    const vowels = [_][]const u8{ "A", "AE", "YA", "YAE", "EO", "E", "YEO", "YE", "O", "WA", "WAE", "OE", "YO", "U", "WEO", "WE", "WI", "YU", "EU", "YI", "I" };
    const trailing = [_][]const u8{ "", "G", "GG", "GS", "N", "NJ", "NH", "D", "L", "LG", "LM", "LB", "LS", "LT", "LP", "LH", "M", "B", "BS", "S", "SS", "NG", "J", "C", "K", "T", "P", "H" };

    fn write(cp: u21, buffer: *Buffer) []const u8 {
        const index: usize = cp - first;
        const parts = [_][]const u8{
            prefix,
            leading[index / (vowels.len * trailing.len)],
            vowels[(index / trailing.len) % vowels.len],
            trailing[index % trailing.len],
        };
        var len: usize = 0;
        for (parts) |part| {
            @memcpy(buffer[len..][0..part.len], part);
            len += part.len;
        }
        return buffer[0..len];
    }

    /// The vowel is the letters between two runs of consonants, so the three parts are found
    /// without trying any.
    fn find(folded: []const u8) ?u21 {
        if (!std.mem.startsWith(u8, folded, folded_prefix)) return null;
        const text = folded[folded_prefix.len..];
        const vowel = std.mem.findAny(u8, text, "AEIOUWY") orelse return null;
        const end = std.mem.findNonePos(u8, text, vowel, "AEIOUWY") orelse text.len;
        const l = indexOf(&leading, text[0..vowel]) orelse return null;
        const v = indexOf(&vowels, text[vowel..end]) orelse return null;
        const t = indexOf(&trailing, text[end..]) orelse return null;
        return first + (l * @as(u21, vowels.len) + v) * @as(u21, trailing.len) + t;
    }

    fn indexOf(comptime parts: []const []const u8, text: []const u8) ?u21 {
        return for (parts, 0..) |part, i| {
            if (std.mem.eql(u8, part, text)) break @intCast(i);
        } else null;
    }
};

test "a code point's name, and a name's code point" {
    var buffer: Buffer = undefined;
    try std.testing.expectEqualStrings("LATIN SMALL LETTER A WITH ACUTE", of(0xe1, &buffer).?);
    try std.testing.expectEqualStrings("CJK UNIFIED IDEOGRAPH-4E00", of(0x4e00, &buffer).?);
    try std.testing.expectEqualStrings("HANGUL SYLLABLE GAG", of(0xac01, &buffer).?);
    try std.testing.expectEqual(@as(?[]const u8, null), of(0x9, &buffer));
    try std.testing.expectEqual(@as(?[]const u8, null), of(0xd800, &buffer));
    try std.testing.expectEqual(@as(?[]const u8, null), of(0x10ffff, &buffer));
    try std.testing.expectEqual(@as(?[]const u8, null), of(0x1fffff, &buffer));

    try std.testing.expectEqual(0xe1, find("LATIN SMALL LETTER A WITH ACUTE", .exact).?);
    try std.testing.expectEqual(0x4e00, find("CJK UNIFIED IDEOGRAPH-4E00", .exact).?);
    try std.testing.expectEqual(0xac01, find("HANGUL SYLLABLE GAG", .exact).?);
    for ([_][]const u8{ "", "-", "LATIN SMALL LETTER", "CJK UNIFIED IDEOGRAPH-", "CJK UNIFIED IDEOGRAPH-4E0", "CJK UNIFIED IDEOGRAPH-04E00", "CJK UNIFIED IDEOGRAPH-4E0G", "CJK UNIFIED IDEOGRAPH-0041", "HANGUL SYLLABLE", "HANGUL SYLLABLE GAGA", "HANGUL SYLLABLE Q", &@as([200]u8, @splat('A')) }) |text| {
        try std.testing.expectEqual(@as(?u21, null), find(text, .exact));
        try std.testing.expectEqual(@as(?u21, null), find(text, .loose));
    }
}

test "names compare loosely by LM2, and exactly byte for byte" {
    try std.testing.expectEqual(0x200b, find("zero-width space", .loose).?);
    try std.testing.expectEqual(0x200b, find("ZERO_WIDTH_SPACE", .loose).?);
    try std.testing.expectEqual(@as(?u21, null), find("zero width space", .exact));
    try std.testing.expectEqual(@as(?u21, null), find("ZERO-WIDTH SPACE", .exact));
    try std.testing.expectEqual(0xac01, find("hangul syllable gag", .loose).?);
    try std.testing.expectEqual(0x4e00, find("cjk unified ideograph 4e00", .loose).?);
    // A hyphen that is not within a word counts, and so does the one of O-E.
    try std.testing.expectEqual(0x0f60, find("tibetan letter -a", .loose).?);
    try std.testing.expectEqual(0x0f68, find("tibetan letter a", .loose).?);
    try std.testing.expectEqual(0x1180, find("hangul jungseong o-e", .loose).?);
    try std.testing.expectEqual(0x116c, find("hangul jungseong oe", .loose).?);
    try std.testing.expectEqual(0x1180, find("HANGUL JUNGSEONG O-E", .exact).?);
}

test "a control character has aliases, and they find it" {
    var buffer: Buffer = undefined;
    try std.testing.expectEqual(@as(?[]const u8, null), of(0xa, &buffer));
    const line_feed = aliases(0xa);
    try std.testing.expectEqualStrings("LINE FEED", line_feed[0].name);
    try std.testing.expectEqual(Kind.control, line_feed[0].kind);
    try std.testing.expectEqual(0xa, find("LF", .exact).?);
    try std.testing.expectEqual(0xa0, find("nbsp", .loose).?);
    // BELL is U+1F514's name, so U+0007 is ALERT.
    try std.testing.expectEqual(0x1f514, find("BELL", .exact).?);
    try std.testing.expectEqual(0x7, find("ALERT", .exact).?);
    try std.testing.expectEqual(0, aliases('a').len);
    // The corrected name finds the code point, and the name stays what it was.
    try std.testing.expectEqual(0xfe18, find("PRESENTATION FORM FOR VERTICAL RIGHT WHITE LENTICULAR BRACKET", .exact).?);
    try std.testing.expectEqualStrings("PRESENTATION FORM FOR VERTICAL RIGHT WHITE LENTICULAR BRAKCET", of(0xfe18, &buffer).?);
}
