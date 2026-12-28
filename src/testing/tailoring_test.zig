//! Tailorings read from rules in CLDR's syntax (UTS #35, part 5): what each
//! kind of rule does to the order, on the examples the standard and the
//! languages' own rules give; that sort keys agree with comparing under one;
//! what is refused; and that no rule text, whatever it holds, does more than
//! fail.
const std = @import("std");
const shakedown = @import("shakedown");
const collation = @import("../collation.zig");
const tailoring = @import("../tailoring.zig");
const normalize = @import("../normalize.zig");

const gen = shakedown.gen;
const Order = std.math.Order;

fn keyOrder(a: []const u8, b: []const u8, options: collation.Options) !Order {
    var buffers: [2][4096]u8 = undefined;
    var x: std.Io.Writer = .fixed(&buffers[0]);
    var y: std.Io.Writer = .fixed(&buffers[1]);
    try collation.sortKey(&x, a, options);
    try collation.sortKey(&y, b, options);
    return std.mem.order(u8, x.buffered(), y.buffered());
}

fn expectOrder(want: Order, a: []const u8, b: []const u8, options: collation.Options) !void {
    errdefer std.debug.print("{s} and {s}, want .{t}\n", .{ a, b, want });
    try std.testing.expectEqual(want, collation.compare(a, b, options));
    try std.testing.expectEqual(want.invert(), collation.compare(b, a, options));
    try std.testing.expectEqual(want, try keyOrder(a, b, options));
}

/// Under `rules` and the options they ask for, each of `texts` sorts before
/// every one after it.
fn expectAscending(rules: []const u8, texts: []const []const u8) !void {
    var room: tailoring.Room(64) = .{};
    const language = try tailoring.parse(rules, &.{}, room.buffers(), null);
    for (texts, 0..) |a, i| for (texts[i + 1 ..]) |b| try expectOrder(.lt, a, b, language.options());
}

/// Under `rules`, `a` and `b` are the same at `strength`.
fn expectSame(rules: []const u8, strength: collation.Strength, a: []const u8, b: []const u8) !void {
    var room: tailoring.Room(64) = .{};
    const language = try tailoring.parse(rules, &.{}, room.buffers(), null);
    var options = language.options();
    options.strength = strength;
    try expectOrder(.eq, a, b, options);
}

test "a letter of its own, with its case" {
    // Spanish.
    const rules = "&N<\u{f1}<<<\u{d1}";
    try expectAscending(rules, &.{ "n", "N", "nz", "\u{f1}", "\u{d1}", "\u{f1}a", "n\u{303}b", "o" });
    try expectSame(rules, .identical, "\u{f1}", "n\u{303}");
    // Across a mark that does not block it: n with a dot below and a tilde.
    try expectSame(rules, .primary, "\u{f1}", "n\u{323}\u{303}");
    // Swedish: after z, which is before the next letter the root has.
    try expectAscending("&[before 1]\u{1c0}<\u{e5}<<<\u{c5}<\u{e4}<<<\u{c4}<<\u{e6}<<<\u{c6}<\u{f6}<<<\u{d6}<<\u{f8}<<<\u{d8}", &.{ "a", "z", "zz", "\u{e5}", "\u{c5}", "\u{e5}a", "\u{e4}", "\u{c4}", "\u{e6}", "\u{c6}", "\u{e4}a", "\u{f6}", "\u{d6}", "\u{f8}", "\u{1c0}" });
}

test "a sequence as one letter" {
    // Czech ch, after h.
    const rules = "&H<ch<<<cH<<<Ch<<<CH";
    try expectAscending(rules, &.{ "c", "cg", "cz", "d", "h", "hz", "ch", "cH", "Ch", "CH", "cha", "i" });
    // Where texts share a beginning that ends inside the sequence.
    try expectAscending(rules, &.{ "ac", "aci", "ahz", "ach", "ai" });
    // Its case is mixed, between upper and lower.
    try expectAscending(rules ++ "[caseFirst upper]", &.{ "H", "h", "CH", "cH", "Ch", "ch" });
    try expectAscending(rules ++ "[strength 1][caseLevel on]", &.{ "h", "H", "ch", "Ch", "CH" });
}

test "an accent's difference, on more than one letter" {
    // The German phone book: like ae, after it by an accent.
    const rules = "&AE<<\u{e4}<<<\u{c4}&OE<<\u{f6}<<<\u{d6}&UE<<\u{fc}<<<\u{dc}";
    try expectAscending(rules, &.{ "ad", "ae", "\u{e4}", "\u{c4}", "aeb", "\u{e4}b", "af", "oe", "\u{f6}", "of" });
    try expectSame(rules, .primary, "M\u{fc}ller", "Mueller");
}

test "the order rules are given in" {
    // Each reset places right after it, before what an earlier rule placed.
    try expectAscending("&a<q&a<r", &.{ "a", "az", "r", "q", "b" });
    // A stronger difference passes over the weaker ones that follow a letter.
    try expectAscending("&a<<<q<<r<s", &.{ "a", "q", "A", "r", "s", "b" });
    // A reset to a sequence that a rule placed.
    try expectAscending("&b<ch&ch<x", &.{ "b", "ch", "x", "c" });
    // The later of two rules for one character.
    try expectAscending("&a<q&c<q", &.{ "a", "b", "c", "q", "d" });
    // No rules, no change.
    try expectAscending("# nothing\n", &.{ "a", "\u{e1}", "b" });
}

test "lists, expansions, equality and quoting" {
    try expectAscending("&a <* qr-t", &.{ "a", "q", "r", "s", "t", "b" });
    try expectAscending("&a<<*xy", &.{ "a", "A", "x", "y", "ab" });
    // k sorts as c and then h; what follows it follows c.
    try expectSame("&c=k/h", .tertiary, "kz", "chz");
    try expectAscending("&c<k/h<q", &.{ "c", "cz", "k", "kz", "q", "d" });
    try expectSame("&a='-'", .tertiary, "b-", "ba");
    try expectSame("&a=\\-", .tertiary, "b-", "ba");
    try expectSame("&a=''", .tertiary, "b'", "ba");
    try expectSame("&a='x''y'", .tertiary, "x'y", "a");
    try expectSame("&a='\\\\'", .tertiary, "b\\", "ba");
}

test "a code point by its number" {
    // Finnish: after d with a short stroke overlay.
    try expectAscending("&D\\u0335<<\u{111}<<<\u{110}", &.{ "d", "d\u{335}", "\u{111}", "\u{110}", "e" });
    try expectAscending("&a<\\U0001F600", &.{ "a", "\u{1f600}", "b" });
    // White space and syntax are quoted, by number too (UTS #35's example).
    try expectSame("&'\\u0020'='\\u3000'", .tertiary, "a b", "a\u{3000}b");
}

test "a comment ends with its line, however that ends" {
    inline for (.{ "\n", "\r", "\r\n", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}" }) |end| {
        try expectAscending("# &a<z" ++ end ++ "&a<q # &a<z" ++ end, &.{ "a", "q", "b", "z" });
    }
}

test "what has no weight" {
    // It can lend that to another character, and has a place after it for an
    // accent or a case, but none for a letter.
    try expectSame("&\u{ad}=x", .tertiary, "axb", "ab");
    try expectSame("&[last tertiary ignorable]=x", .tertiary, "axb", "ab");
    try expectRefused(error.InvalidReset, 3, "&\u{ad}<x");
    try expectAscending("&\u{ad}<<<x", &.{ "a", "ax", "a\u{301}", "b" });
}

test "thousands of resets, to one place and to the one before" {
    const gpa = std.testing.allocator;
    const count = 8000;
    const buffers: tailoring.Buffers = .{
        .entries = try gpa.alloc(collation.Tailoring.Entry, count),
        .code_points = try gpa.alloc(u21, count),
        .elements = try gpa.alloc(collation.Element, count),
        .nodes = try gpa.alloc(tailoring.Node, count),
        .families = try gpa.alloc(tailoring.Family, count),
    };
    defer inline for (@typeInfo(tailoring.Buffers).@"struct".field_names) |name| gpa.free(@field(buffers, name));
    var rules: std.Io.Writer.Allocating = .init(gpa);
    defer rules.deinit();
    // Each right after a, then each right before b; so the first half is
    // read from the last to the first, and the second as it is written.
    for (0..count / 2) |k| try rules.writer.print("&a<{u}", .{@as(u21, @intCast(0x4e00 + k))});
    for (count / 2..count) |k| try rules.writer.print("&[before 1]b<{u}", .{@as(u21, @intCast(0x4e00 + k))});
    const language = try tailoring.parse(rules.written(), &.{}, buffers, null);
    const o = language.options();
    try expectOrder(.lt, "a", "\u{4e01}", o);
    try expectOrder(.gt, "\u{4e00}", "\u{4e01}", o);
    try expectOrder(.gt, "\u{4e00}", "\u{5d9f}", o);
    try expectOrder(.lt, "\u{4e00}", "\u{5da0}", o);
    try expectOrder(.lt, "\u{5da0}", "\u{5da1}", o);
    try expectOrder(.lt, "\u{6d3f}", "b", o);
}

test "how long a sort key is" {
    var room: tailoring.Room(4) = .{};
    const language = try tailoring.parse("&n<\u{f1}&a<<x<<<y", &.{}, room.buffers(), null);
    var buffer: [64]u8 = undefined;
    for ([_][]const u8{ "bcd", "bcd", "b\u{f1}d", "bxd", "byd" }, [_]usize{ 19, 25, 25, 29, 32 }, 0..) |text, bytes, k| {
        var w: std.Io.Writer = .fixed(&buffer);
        try collation.sortKey(&w, text, if (k == 0) .{} else language.options());
        // Two bytes or four for each primary, two for each secondary, one for
        // each tertiary, two separators of two; four more for x's place, which
        // y has too, and three for y's own.
        try std.testing.expectEqual(bytes, w.buffered().len);
    }
}

test "before a character" {
    try expectAscending("&[before 1]b<q<r", &.{ "a", "az", "q", "r", "b" });
    try expectAscending("&b<x&[before 1]x<q&[before 1]x<r", &.{ "b", "q", "r", "x", "c" });
    try expectSame("&[before 2]a<<q", .primary, "a", "q");
    try expectAscending("&[before 2]a<<q", &.{ "q", "a", "A", "ab" });
    try expectSame("&[before 3]a<<<q", .secondary, "a", "q");
    try expectAscending("&[before 3]a<<<q", &.{ "q", "a", "\u{e1}" });
}

test "Han after every letter and before the rest of it" {
    const rules = "&[last regular]<*\u{4e59}\u{4e00}";
    try expectAscending(rules, &.{ "a", "\u{3042}", "\u{4e59}", "\u{4e00}", "\u{4e01}" });
    // An implicit weight is two elements; an accent's difference is on the first.
    try expectAscending("&\u{4e00}<<<q<x", &.{ "\u{4e00}", "q", "x", "\u{4e01}" });
    try expectSame("&\u{4e00}<<<q<x", .secondary, "\u{4e00}", "q");
    // A letter after it has the plain case, whatever it was placed after.
    try expectAscending("&\u{4e00}<<<q<x<<<X", &.{ "q", "x", "X", "\u{4e01}" });
}

test "scripts in another order" {
    const latin = "a";
    const greek = "\u{3b1}";
    const cyrillic = "\u{431}";
    const kana = "\u{3042}";
    const han = "\u{4e00}";
    try expectAscending("", &.{ " ", "1", latin, greek, cyrillic, kana, han });
    try expectAscending("[reorder Cyrl]", &.{ " ", "1", cyrillic, "\u{44f}", latin, "z", greek, kana, han });
    try expectAscending("[reorder Kana Grek]", &.{ "1", kana, greek, latin, cyrillic, han });
    try expectAscending("[reorder Hani]", &.{ "1", han, "\u{9fa5}", latin, greek, kana });
    // An unassigned code point is one of the others.
    try expectAscending("[reorder Grek Zzzz Latn]", &.{ "1", greek, cyrillic, kana, han, "\u{378}", latin, "z" });
    try expectAscending("[reorder Hani]", &.{ han, latin, "\u{378}" });
    try expectAscending("[reorder others Latn]", &.{ "1", greek, cyrillic, kana, han, latin });
    // What the rules place goes with the script it was placed in.
    try expectAscending("[reorder Cyrl]&\u{431}<q&a<x", &.{ "1", cyrillic, "q", "\u{44f}", latin, "x", "b", greek });
    try expectAscending("[reorder Hani]&[last regular]<*\u{4e59}", &.{ "1", "\u{4e59}", han, latin });
    // Numbers stay before the letters.
    try expectAscending("[reorder Cyrl][numericOrdering on]", &.{ "2", "10", cyrillic, latin });
}

test "the settings a rule text gives" {
    var room: tailoring.Room(1) = .{};
    const language = try tailoring.parse("[strength 2][alternate shifted][backwards 2][caseFirst lower][caseLevel on][numericOrdering on][normalization on]", &.{}, room.buffers(), null);
    const o = language.options();
    try std.testing.expectEqual(collation.Strength.secondary, o.strength);
    try std.testing.expect(o.alternate == .shifted and o.case_first == .lower);
    try std.testing.expect(o.backwards and o.case_level and o.numeric);
    try std.testing.expectEqual(&language, o.tailoring.?);
    // A hint, whose set may hold what is syntax elsewhere.
    try expectAscending("[optimize [q-s &<]\n]&a<q", &.{ "a", "q", "b" });
    try expectRefused(error.InvalidRule, 0, "[optimize qrs]&a<q");
    // Canadian French.
    try expectAscending("[backwards 2]", &.{ "cote", "c\u{f4}te", "cot\u{e9}", "c\u{f4}t\u{e9}" });
}

test "the root's sequences that begin with a character suppressed weigh as their characters do apart" {
    const primary: collation.Options = .{ .strength = .primary };
    // The root has a letter of its own in \u{439}, \u{438} and a breve.
    try std.testing.expectEqual(Order.gt, collation.compare("\u{439}", "\u{438}", primary));
    var serbian_room: tailoring.Room(4) = .{};
    const serbian = try tailoring.parse("[reorder Cyrl]\n[suppressContractions [\u{418}\u{438}]]&\u{434}<\u{452}", &.{}, serbian_room.buffers(), null);
    var o = serbian.options();
    try std.testing.expectEqual(Order.gt, collation.compare("\u{439}", "\u{438}", o));
    try std.testing.expectEqual(Order.lt, collation.compare("\u{439}", "\u{43a}", o));
    o.strength = .primary;
    try std.testing.expectEqual(Order.eq, collation.compare("\u{439}", "\u{438}", o));
    // Another letter's stay: \u{453} is \u{433} and an acute.
    try std.testing.expectEqual(collation.compare("\u{453}", "\u{433}", primary), collation.compare("\u{453}", "\u{433}", o));
    // Under the root a Thai vowel written before its consonant sorts after it.
    const written = "\u{e40}\u{e01}";
    try std.testing.expectEqual(Order.lt, collation.compare(written, "\u{e02}", primary));
    var thai_room: tailoring.Room(1) = .{};
    const search = try tailoring.parse("[suppressContractions [\u{e40}-\u{e44} \u{ec0}-\u{ec4} \u{aab5}\\u19B5-\\u19B7]]", &.{}, thai_room.buffers(), null);
    o = search.options();
    o.strength = .primary;
    try std.testing.expectEqual(Order.gt, collation.compare(written, "\u{e02}", o));
    // The root's "l\u{b7}" is a middle dot after an l: the dot is what is named.
    try std.testing.expectEqual(Order.eq, collation.compare("l\u{b7}", "l", primary));
    const dot = try tailoring.parse("[suppressContractions [\u{b7}\u{387}]]", &.{}, thai_room.buffers(), null);
    o = dot.options();
    o.strength = .primary;
    try std.testing.expectEqual(Order.gt, collation.compare("l\u{b7}", "l", o));
}

test "rules of other texts stand where [import] names them" {
    const imports = [_]tailoring.Import{
        .{ .name = "hr", .rules = "[reorder Latn Cyrl]&C<\u{10d}<<<\u{10c}" },
        .{ .name = "both", .rules = "[import hr]&D<dz" },
        .{ .name = "round", .rules = "&a<b[import round]" },
        .{ .name = "wrong", .rules = "&a<b  <" },
    };
    var room: tailoring.Room(8) = .{};
    const language = try tailoring.parse("[import both]&dz<q", &imports, room.buffers(), null);
    const words = [_][]const u8{ "c", "\u{10d}", "\u{10c}", "d", "dz", "q", "e", "\u{431}" };
    for (words[0 .. words.len - 1], words[1..]) |a, b| try expectOrder(.lt, a, b, language.options());
    var failed: @import("../domains.zig").Bytes = .fromRaw(0);
    try std.testing.expectError(error.MissingImport, tailoring.parse("&a<b [import none]", &imports, room.buffers(), &failed));
    try std.testing.expectEqual(5, failed.raw());
    // An error in what is imported is at its import; a text that imports itself ends.
    try std.testing.expectError(error.InvalidRule, tailoring.parse("&a<b [import wrong]", &imports, room.buffers(), &failed));
    try std.testing.expectEqual(5, failed.raw());
    var more: tailoring.Room(32) = .{};
    try std.testing.expectError(error.MissingImport, tailoring.parse("[import round]", &imports, more.buffers(), null));
}

test "what has no letter's weight is placed among the accents, and below them" {
    var room: tailoring.Room(8) = .{};
    // Arabic: vowel marks count as case does, and after it.
    const arabic = try tailoring.parse("&[last secondary ignorable]<<<\u{64b}<<<\u{64c}", &.{}, room.buffers(), null);
    var o = arabic.options();
    const word = "\u{628}\u{62a}";
    const marked = "\u{628}\u{64b}\u{62a}";
    const other = "\u{628}\u{64c}\u{62a}";
    try expectOrder(.lt, word, marked, o);
    try expectOrder(.lt, marked, other, o);
    try expectOrder(.gt, "\u{628}\u{62c}", other, o);
    o.strength = .secondary;
    try expectOrder(.eq, word, marked, o);
    // Without the rule a mark is an accent.
    try expectOrder(.lt, word, marked, .{ .strength = .secondary });
    // Urdu puts them after what has no weight at all.
    const urdu = try tailoring.parse("&[last tertiary ignorable]<<<\u{610}<<<\u{611}", &.{}, room.buffers(), null);
    try expectOrder(.lt, word, "\u{628}\u{610}\u{62a}", urdu.options());
    try expectOrder(.lt, "\u{628}\u{610}\u{62a}", "\u{628}\u{611}\u{62a}", urdu.options());
    // An accent before all the root's, and one after them.
    const accents = try tailoring.parse("&[first secondary ignorable]<<x&[last primary ignorable]<<y&[first primary ignorable]=z", &.{}, room.buffers(), null);
    const ascending = [_][]const u8{ "a", "ax", "az", "a\u{301}", "ay", "b" };
    for (ascending[0 .. ascending.len - 1], ascending[1..]) |a, b| try expectOrder(.lt, a, b, accents.options());
    // A letter has no place among them.
    try expectRefused(error.InvalidReset, 27, "&[last secondary ignorable]<b");
    try expectRefused(error.InvalidReset, 37, "&[before 2][last tertiary ignorable] <<b");
}

test "the weights of the root's accents are what the positions among them say" {
    var least: u32 = std.math.maxInt(u32);
    var most: u32 = 0;
    for (0..0x110000) |cp| {
        var buffer: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(@intCast(cp), &buffer) catch continue;
        var it: collation.Elements = .init(buffer[0..len], .{});
        while (it.next()) |element| {
            if (element.primary != 0) try std.testing.expect(element.secondary == collation.Element.common_secondary or element.continues());
            try std.testing.expect(element.tertiary < 0x1f << 16);
            if (element.primary != 0 or element.secondary == 0) continue;
            least = @min(least, element.secondary);
            most = @max(most, element.secondary);
        }
    }
    try std.testing.expectEqual(0x21 << 16, least);
    try std.testing.expectEqual(0x127 << 16, most);
}

test "[reorder] moves what is before the letters where it names it" {
    const greek = "\u{3b1}";
    try expectAscending("[reorder others digit]", &.{ " ", "_", "`", "$", "a", greek, "\u{4e00}", "1", "2" });
    try expectAscending("[reorder digit]", &.{ " ", "_", "`", "$", "1", "2", "a", greek });
    try expectAscending("[reorder Latn digit]", &.{ " ", "$", "a", "1", greek });
    try expectAscending("[reorder currency others space]", &.{ "_", "`", "1", "$", "a", greek, " " });
    // A number goes with the digits, before what only looks like one.
    try expectAscending("[reorder others digit][numericOrdering on]", &.{ "$", "\u{20ac}", "z", "\u{4e00}", "2", "10", "\u{2070}" });
    try expectAscending("[reorder currency digit][numericOrdering on]&'$'<q", &.{ " ", "$", "q", "2", "10", "a" });
}

test "every currency sign, digit and space of the root is in the group it is named for" {
    const properties = @import("../properties.zig");
    const groups = [_]struct { first: u21, next: u21, category: properties.GeneralCategory }{
        .{ .first = '\t', .next = '_', .category = .space_separator },
        .{ .first = 0xa4, .next = '0', .category = .currency_symbol },
        .{ .first = '0', .next = 'a', .category = .decimal_number },
    };
    for (groups) |g| {
        const first = collation.rootElement(g.first).?.primary;
        const next = collation.rootElement(g.next).?.primary;
        for (0..0x110000) |cp| {
            if (properties.generalCategory(@intCast(cp)) != g.category) continue;
            const element = collation.rootElement(@intCast(cp)) orelse continue;
            if (element.primary == 0) continue;
            try std.testing.expect(element.primary >= first and element.primary < next);
        }
    }
}

test "a place that holds after a prefix, and a level below case: Japanese" {
    var room: tailoring.Room(32) = .{};
    // CLDR's rules for a, i, ka and ha: the length mark weighs as the vowel before it, below its small kana.
    const rules = "[reorder Latn Kana Hani]&\u{309d}<<<<\u{30fd}" ++
        "&[before 3]\u{3041}<<<\u{3041}|\u{30fc}=\u{3042}|\u{30fc}=\u{304b}|\u{30fc}=\u{306f}|\u{30fc}<<<<\u{30ab}|\u{30fc}=\u{30a2}|\u{30fc}" ++
        "&[before 3]\u{306f}<<<\u{306f}|\u{309d}<<<<\u{30cf}|\u{30fd}" ++
        "&\u{3042}<<<<\u{30a2}&\u{3044}<<<<\u{30a4}&\u{304b}<<<<\u{30ab}&\u{306f}<<<<\u{30cf}";
    const japanese = try tailoring.parse(rules, &.{}, room.buffers(), null);
    var o = japanese.options();
    const ascending = [_][]const u8{ "z", "\u{3042}", "\u{304b}\u{30fc}", "\u{304b}\u{3042}", "\u{304b}\u{3044}", "\u{306f}\u{309d}", "\u{306f}\u{306f}", "\u{4e00}" };
    for (ascending[0 .. ascending.len - 1], ascending[1..]) |a, b| try expectOrder(.lt, a, b, o);
    // The two syllabaries are alike but at the fourth level, prefixes too.
    const alike = [_][2][]const u8{ .{ "\u{304b}", "\u{30ab}" }, .{ "\u{304b}\u{30fc}", "\u{30ab}\u{30fc}" }, .{ "\u{306f}\u{309d}", "\u{30cf}\u{30fd}" } };
    for (alike) |pair| try expectOrder(.eq, pair[0], pair[1], o);
    o.strength = .quaternary;
    for (alike) |pair| try expectOrder(.lt, pair[0], pair[1], o);
    // The mark alone has no such place.
    try expectOrder(collation.compare("x\u{30fc}", "x\u{3042}", .{}), "x\u{30fc}", "x\u{3042}", japanese.options());
}

test "a prefix weighs what the last rule for it says, and may have one of its own" {
    var room: tailoring.Room(8) = .{};
    try expectRefused(error.InvalidRule, 6, "&z<a|b|c");
    const language = try tailoring.parse("&z<a|b&y<ab|c&x<a", &.{}, room.buffers(), null);
    const o = language.options();
    // "ab" is an a after x and a b after z; "abc" goes on with a c after y.
    try expectOrder(.gt, "ab", "x", o);
    try expectOrder(.lt, "ab", "y", o);
    try expectOrder(.gt, "ab", "az", o);
    try expectOrder(.lt, "abc", "abz", o);
    try expectOrder(.gt, "abc", "aby", o);
}

fn expectRefused(want: tailoring.ParseError, at: usize, rules: []const u8) !void {
    errdefer std.debug.print("rules: {s}\n", .{rules});
    var room: tailoring.Room(8) = .{};
    var failed: @import("../domains.zig").Bytes = .fromRaw(0);
    try std.testing.expectError(want, tailoring.parse(rules, &.{}, room.buffers(), &failed));
    try std.testing.expectEqual(at, failed.raw());
}

test "what is refused, and where" {
    try expectRefused(error.InvalidRule, 0, "a<b");
    // White space ends a list too.
    try expectRefused(error.InvalidRule, 6, "&a<*b c");
    try expectRefused(error.InvalidRule, 3, "&a b");
    try expectRefused(error.InvalidRule, 1, "&");
    try expectRefused(error.InvalidRule, 3, "&a<");
    try expectRefused(error.InvalidRule, 5, "&a<'b");
    try expectRefused(error.InvalidRule, 3, "&a<\\");
    try expectRefused(error.InvalidRule, 3, "&a<\\u33");
    try expectRefused(error.InvalidRule, 3, "&a<\\u33zz");
    try expectRefused(error.InvalidRule, 3, "&a<\\ud800");
    try expectRefused(error.InvalidRule, 3, "&a<\\U00110000");
    // A number does not quote, and a quoted backslash is written twice.
    try expectRefused(error.InvalidRule, 3, "&a<\\u002d");
    try expectRefused(error.InvalidRule, 4, "&a<'\\-'");
    try expectRefused(error.Unsupported, 3, "&a<\\n");
    // The code points that keep the root's weights.
    try expectRefused(error.InvalidRule, 3, "&a<\\uFFFE");
    try expectRefused(error.InvalidRule, 1, "&\u{ffff}<a");
    // A list holds no character that normalization changes or moves.
    try expectRefused(error.InvalidRule, 6, "&a<*\u{e4}");
    try expectRefused(error.InvalidRule, 6, "&a<*\u{323}");
    try expectRefused(error.InvalidRule, 0, "[reorder Grek Latn Grek]");
    try expectRefused(error.InvalidRule, 0, "[strength");
    try expectRefused(error.InvalidRule, 0, "[strength 7]");
    try expectRefused(error.InvalidRule, 7, "&a<*c-b");
    try expectRefused(error.InvalidRule, 3, "&a<\xff");
    try expectRefused(error.InvalidReset, 0, "<b");
    // Nothing is a letter after what has no letter's weight.
    try expectRefused(error.InvalidReset, 3, "&\u{301}<b");
    try expectRefused(error.InvalidReset, 13, "&[before 1]a <<b");
    try expectRefused(error.InvalidReset, 16, "&[before 2]a<<b <c");
    try expectRefused(error.InvalidRule, 2, "&a<<<<<b");
    try expectRefused(error.InvalidRule, 5, "&a<b|");
    try expectRefused(error.InvalidRule, 3, "&a<|b");
    try expectRefused(error.TooLong, 2, "&a<abcdefgh|ijklmnopq");
    try expectRefused(error.MissingImport, 0, "[import de-u-co-phonebk]");
    try expectRefused(error.InvalidRule, 0, "[import]");
    try expectRefused(error.InvalidRule, 0, "[suppressContractions ab]");
    try expectRefused(error.InvalidRule, 0, "[suppressContractions []]");
    try expectRefused(error.InvalidRule, 0, "[suppressContractions [a]");
    try expectRefused(error.InvalidRule, 0, "[suppressContractions [b-a]]");
    try expectRefused(error.InvalidRule, 0, "[suppressContractions [-a]]");
    try expectRefused(error.InvalidRule, 0, "[suppressContractions [a-c-e]]");
    try expectRefused(error.Unsupported, 0, "[suppressContractions [[a]]]");
    try expectRefused(error.Unsupported, 0, "[suppressContractions [^a]]");
    // It takes back what the root has, not what a rule placed.
    try expectRefused(error.Unsupported, 5, "&a<ch[suppressContractions [c]]");
    try expectRefused(error.TooLong, 0, "[suppressContractions [abcdefghijklmnop q]]");
    try expectRefused(error.InvalidRule, 0, "[reorder digit Latn digit]");
    try expectRefused(error.Unsupported, 0, "[reorder Tang]");
    try expectRefused(error.Unsupported, 1, "&[first variable]<b");
    try expectRefused(error.TooLong, 2, "&a<abcdefghijklmnopq");
}

test "a sequence of the most code points, and one element too many" {
    var room: tailoring.Room(8) = .{};
    _ = try tailoring.parse("&a<abcdefghijklmnop", &.{}, room.buffers(), null);
    // U+FDFA has 18 elements in the root.
    try std.testing.expectError(error.TooLong, tailoring.parse("&\u{fdfa}\u{fdfa}<b", &.{}, room.buffers(), null));
}

test "buffers too small in any one part are refused, and just enough are taken" {
    const rules = "&N<\u{f1}<<<\u{d1}&C<ch/x";
    var room: tailoring.Room(16) = .{};
    const whole = room.buffers();
    _ = try tailoring.parse(rules, &.{}, whole, null);
    // Three sequences of two code points; elements 1, 1 and 2; a node each;
    // the lists after n, after ñ's case, and after c.
    const needs = .{ .entries = 3, .code_points = 6, .elements = 4, .nodes = 3, .families = 3 };
    inline for (@typeInfo(tailoring.Buffers).@"struct".field_names) |name| {
        var less = whole;
        @field(less, name) = @field(whole, name)[0..@field(needs, name)];
        _ = try tailoring.parse(rules, &.{}, less, null);
        for (0..@field(needs, name)) |n| {
            @field(less, name) = @field(whole, name)[0..n];
            try std.testing.expectError(error.OutOfRoom, tailoring.parse(rules, &.{}, less, null));
        }
    }
}

test "finding by a language's letters" {
    var room: tailoring.Room(8) = .{};
    const spanish = try tailoring.parse("&N<\u{f1}<<<\u{d1}[strength 1]", &.{}, room.buffers(), null);
    const text = "ma\u{f1}ana MANANA";
    const found = collation.find(text, "manana", spanish.options()).?;
    try std.testing.expectEqualStrings("MANANA", found.of(text));
    try std.testing.expectEqual(0, collation.find(text, "manana", .{ .strength = .primary }).?.start.raw());
    try std.testing.expectEqualStrings("ma\u{f1}ana", collation.find(text, "MA\u{d1}ANA", spanish.options()).?.of(text));
}

/// What the property below sorts: letters its rules place, alone and in
/// sequences, others, marks, digits, and what the root contracts.
const pieces = [_][]const u8{ "a", "c", "C", "s", "z", "d", "h", "H", "q", "\u{301}", "\u{308}", "\u{323}", "-", " ", "1", "02", "\u{431}", "\u{438}", "\u{306}", "\u{3b1}", "\u{4e00}", "\u{e40}", "\u{e01}", "\u{ad}", "\u{ffff}", "\xff" };

const languages = [_][]const u8{
    "&c<cs<<<Cs<<<CS&d<dz<dzs&s<sz<<<Sz&a<<\u{e4}&o<\u{f6}",
    "[reorder Cyrl][backwards 2]&H<ch<<<cH<<<Ch<<<CH&[before 1]a<q",
    "[caseFirst upper]&a<<<h/c&'-'<s\u{301}&\u{4e00}<<z",
    "[suppressContractions [\u{438}\u{e40}-\u{e44}]]&c<ch",
    "[reorder others digit]&[last secondary ignorable]<<<\u{301}&[first secondary ignorable]<<\u{308}&a<<<<q&c<a|h<<<<s|h/z",
};

fn keysAgree(_: void, case: *shakedown.Case) anyerror!void {
    var room: tailoring.Room(32) = .{};
    const language = try tailoring.parse(gen.oneOf(case.source, []const u8, &languages), &.{}, room.buffers(), null);
    var o = language.options();
    o.strength = gen.oneOf(case.source, collation.Strength, std.enums.values(collation.Strength));
    if (gen.boolean(case.source)) o.alternate = .shifted;
    if (gen.boolean(case.source)) o.case_level = true;
    if (gen.boolean(case.source)) o.numeric = true;
    var a: std.ArrayList(u8) = .empty;
    for (0..gen.intRange(case.source, usize, 0, 8)) |_| try a.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &pieces));
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(case.gpa, a.items);
    for (0..gen.intRange(case.source, usize, 0, 4)) |_| try a.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &pieces));
    for (0..gen.intRange(case.source, usize, 0, 4)) |_| try b.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &pieces));
    case.note("a: {any}\nb: {any}", .{ a.items, b.items });
    try expectOrder(collation.compare(a.items, b.items, o), a.items, b.items, o);
    // Canonically equivalent texts are the same under any tailoring.
    var nfc: std.Io.Writer.Allocating = .init(case.gpa);
    try normalize.write(&nfc.writer, .nfc, a.items);
    try std.testing.expectEqual(Order.eq, collation.compare(a.items, nfc.written(), o));
}

test "under a tailoring sort keys order texts as compare does, shared beginnings and all" {
    try shakedown.check(std.testing.allocator, {}, keysAgree, .{ .cases = 4000 });
}

/// Pieces of rules, so that many texts of them are rules.
const syntax = [_][]const u8{ "&", "<", "<<", "<<<", "=", "*", "-", "/", "|", "'", "\\", "\\u0335", "\\u", "#", "\n", " ", "[", "]", "[before 1]", "[before 2]", "[last regular]", "[reorder Grek]", "[reorder Zzzz Latn]", "[backwards 2]", "[reorder others digit]", "[last secondary ignorable]", "[first primary ignorable]", "<<<<", "[suppressContractions [", "]]", "a", "b", "ch", "\u{e4}", "\u{301}", "\u{4e00}", "0", "\u{fdfa}", "\xf0\x9f" };

fn anyRules(_: void, case: *shakedown.Case) anyerror!void {
    var rules: std.ArrayList(u8) = .empty;
    for (0..gen.intRange(case.source, usize, 0, 24)) |_| try rules.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &syntax));
    case.note("rules: {s}", .{rules.items});
    var room: tailoring.Room(12) = .{};
    var failed: @import("../domains.zig").Bytes = .fromRaw(0);
    const language = tailoring.parse(rules.items, &.{}, room.buffers(), &failed) catch {
        try std.testing.expect(failed.compare(.fromRaw(rules.items.len)) != .gt);
        return;
    };
    // What was read orders texts, one way.
    const texts = [_][]const u8{ "a", "b", "ch", "c", "h", "\u{e4}", "\u{4e00}", "0", "a\u{301}b", "\u{3b1}" };
    for (texts) |a| for (texts) |b| try expectOrder(collation.compare(a, b, language.options()), a, b, language.options());
}

test "any rule text is read or refused, and what is read orders texts" {
    try shakedown.check(std.testing.allocator, {}, anyRules, .{ .cases = 4000 });
}
