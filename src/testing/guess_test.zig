//! Guesses of the encoding of texts whose encoding is known, since the test
//! encodes them: names and sentences in the scripts the candidates are for;
//! what each stronger ground is and is not; and that no bytes are too odd to
//! be guessed at.
const std = @import("std");
const shakedown = @import("shakedown");
const encoding = @import("../encoding.zig");
const guess = @import("../guess.zig");

const gen = shakedown.gen;

fn expectGuess(want: encoding.Encoding, basis: guess.Basis, bytes: []const u8, options: guess.Options) !void {
    const got = guess.encoding(bytes, options);
    errdefer std.debug.print("{any}: {t}, by {t}, {d}\n", .{ bytes, got.encoding, got.basis, got.rating });
    try std.testing.expectEqual(want, got.encoding);
    try std.testing.expectEqual(basis, got.basis);
    try std.testing.expect(got.rating <= 100 and (got.rating > 0) == (basis != .nothing));
}

fn expectRead(encodings: []const encoding.Encoding, text: []const u8) !void {
    for (encodings) |e| {
        var buffer: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buffer);
        try encoding.encode(&w, e, text, .{ .mode = .fatal });
        errdefer std.debug.print("{s} in {t}\n", .{ text, e });
        try expectGuess(e, .reading, w.buffered(), .{});
    }
}

test "texts of each script are read in their encodings" {
    try expectRead(&.{.windows_1252}, "Le c\u{153}ur d\u{e9}\u{e7}u mais l'\u{e2}me plut\u{f4}t na\u{ef}ve");
    try expectRead(&.{.windows_1252}, "\u{bf}D\u{f3}nde est\u{e1} el ni\u{f1}o?");
    try expectRead(&.{.windows_1252}, "caf\u{e9}");
    try expectRead(&.{.windows_1252}, "100 \u{20ac}");
    // Czech and Polish.
    try expectRead(&.{.windows_1250}, "P\u{159}\u{ed}li\u{161} \u{17e}lu\u{165}ou\u{10d}k\u{fd} k\u{16f}\u{148}");
    try expectRead(&.{ .windows_1250, .iso_8859_2 }, "Za\u{17c}\u{f3}\u{142}\u{107} g\u{119}\u{15b}l\u{105} ja\u{17a}\u{144}");
    try expectRead(&.{ .windows_1251, .koi8_u, .ibm866, .iso_8859_5 }, "\u{421}\u{44a}\u{435}\u{448}\u{44c} \u{436}\u{435} \u{435}\u{449}\u{451} \u{44d}\u{442}\u{438}\u{445} \u{43c}\u{44f}\u{433}\u{43a}\u{438}\u{445} \u{431}\u{443}\u{43b}\u{43e}\u{43a}");
    try expectRead(&.{.windows_1253}, "\u{39a}\u{3b1}\u{3bb}\u{3b7}\u{3bc}\u{3ad}\u{3c1}\u{3b1} \u{3ba}\u{3cc}\u{3c3}\u{3bc}\u{3b5}");
    try expectRead(&.{.windows_1255}, "\u{5e9}\u{5dc}\u{5d5}\u{5dd} \u{5e2}\u{5d5}\u{5dc}\u{5dd}, \u{5de}\u{5d4} \u{5e9}\u{5dc}\u{5d5}\u{5de}\u{5da} \u{5d4}\u{5d9}\u{5d5}\u{5dd}?");
    try expectRead(&.{ .windows_1256, .iso_8859_6 }, "\u{645}\u{631}\u{62d}\u{628}\u{627} \u{628}\u{627}\u{644}\u{639}\u{627}\u{644}\u{645}\u{60c} \u{643}\u{64a}\u{641} \u{62d}\u{627}\u{644}\u{643} \u{627}\u{644}\u{64a}\u{648}\u{645}\u{61f}");
    try expectRead(&.{.windows_874}, "\u{e2a}\u{e27}\u{e31}\u{e2a}\u{e14}\u{e35}\u{e0a}\u{e32}\u{e27}\u{e42}\u{e25}\u{e01}");
    try expectRead(&.{ .euc_jp, .shift_jis }, "\u{65b0}\u{3057}\u{3044}\u{30c6}\u{30ad}\u{30b9}\u{30c8} \u{30c9}\u{30ad}\u{30e5}\u{30e1}\u{30f3}\u{30c8}.txt");
    try expectRead(&.{.euc_kr}, "\u{b2e4}\u{b78c}\u{c950} \u{d5cc} \u{ccf3}\u{bc14}\u{d034}\u{c5d0} \u{d0c0}\u{ace0}\u{d30c}");
    try expectRead(&.{.gb18030}, "\u{6211}\u{80fd}\u{541e}\u{4e0b}\u{73bb}\u{7483}\u{800c}\u{4e0d}\u{4f24}\u{8eab}\u{4f53}\u{3002}");
    try expectRead(&.{.big5}, "\u{6211}\u{80fd}\u{541e}\u{4e0b}\u{73bb}\u{7483}\u{800c}\u{4e0d}\u{50b7}\u{8eab}\u{9ad4}\u{3002}");
}

test "the stronger grounds, and what is none of them" {
    try expectGuess(.utf_8, .byte_order_mark, "\xef\xbb\xbfabc", .{});
    try expectGuess(.utf_16le, .byte_order_mark, "\xff\xfea\x00", .{});
    try expectGuess(.utf_16be, .byte_order_mark, "\xfe\xff\x00a", .{});
    try expectGuess(.utf_16le, .zero_bytes, "h\x00i\x00 \x00\x2d\x4e", .{});
    try expectGuess(.utf_16be, .zero_bytes, "\x00h\x00i\x00 \x4e\x2d", .{});
    // Half a code unit more is no whole text of it, but may be a part of one.
    try expectGuess(.utf_16le, .zero_bytes, "h\x00i\x00j", .{ .complete = false });
    try expectGuess(.utf_8, .ascii, "h\x00i\x00j", .{});
    try expectGuess(.iso_2022_jp, .escapes, "\x1b$BF|K\\\x1b(B", .{});
    try expectGuess(.utf_8, .ascii, "\x1b[31mred", .{});
    try expectGuess(.utf_8, .ascii, "", .{});
    try expectGuess(.utf_8, .ascii, "plain", .{});
    try expectGuess(.utf_8, .valid_utf_8, "caf\u{e9}", .{});
    // Cut inside a character.
    try expectGuess(.utf_8, .valid_utf_8, "caf\u{e9} \xe6\x97", .{ .complete = false });
    try std.testing.expect(guess.encoding("caf\u{e9} \xe6\x97", .{}).encoding != .utf_8);
}

test "the caller's candidates, in the caller's order" {
    // Both read it as letters; the first is taken.
    const text = "caf\xe8";
    try expectGuess(.windows_1252, .reading, text, .{ .candidates = &.{ .windows_1252, .windows_1250 } });
    try expectGuess(.windows_1250, .reading, text, .{ .candidates = &.{ .windows_1250, .windows_1252 } });
    // One that cannot be rated is passed over; none at all leaves nothing.
    try expectGuess(.windows_1252, .reading, text, .{ .candidates = &.{ .utf_16le, .windows_1252 } });
    try expectGuess(.utf_8, .nothing, text, .{ .candidates = &.{} });
    // A halfwidth kana among rare ideographs reads little better than nothing.
    try expectGuess(.shift_jis, .reading, "\xb1" ++ "\xe0\x40\xe0\x41\xe0\x42\xe0\x43\xe0\x44\xe0\x45\xe0\x46\xe0\x47\xe0\x48\xe0\x49\xe0\x4a\xe0\x4b\xe0\x4c\xe0\x4d\xe0\x4e\xe0\x4f\xe0\x50", .{ .candidates = &.{.shift_jis} });
    // 0xff is in no text of EUC-KR.
    try expectGuess(.euc_kr, .nothing, "\xff", .{ .candidates = &.{.euc_kr} });
}

fn anyBytes(_: void, case: *shakedown.Case) anyerror!void {
    var bytes: std.ArrayList(u8) = .empty;
    const high = gen.boolean(case.source);
    for (0..gen.intRange(case.source, usize, 0, 40)) |_| try bytes.append(case.gpa, gen.intRange(case.source, u8, if (high) 0x80 else 0, 0xff));
    case.note("bytes: {any}", .{bytes.items});
    const complete = gen.boolean(case.source);
    const got = guess.encoding(bytes.items, .{ .complete = complete });
    try std.testing.expect(got.rating <= 100);
    if (got.basis == .nothing or got.basis == .byte_order_mark) return;
    // What is guessed decodes the bytes.
    var out: std.Io.Writer.Allocating = .init(case.gpa);
    var decoder: encoding.Decoder = .init(got.encoding, .{ .mode = .fatal, .bom = .none });
    try decoder.decode(&out.writer, bytes.items, complete);
    if (got.basis == .valid_utf_8 and complete) try std.testing.expect(std.unicode.utf8ValidateSlice(bytes.items));
}

test "any bytes are guessed at, and decode by the guess" {
    try shakedown.check(std.testing.allocator, {}, anyBytes, .{ .cases = 4000 });
}
