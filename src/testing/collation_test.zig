//! Collation against CLDR's root collation conformance tests: every line of
//! CollationTest_CLDR_NON_IGNORABLE.txt and _SHIFTED.txt sorts after the one
//! before it, by `compare` and by `sortKey`.
const std = @import("std");
const ucd = @import("ucd");
const collation = @import("../collation.zig");

/// A test line's code points as UTF-8; null for a line with a lone
/// surrogate, which UTF-8 cannot hold.
fn utf8Of(line: []const u8, buffer: []u8) !?[]const u8 {
    var n: usize = 0;
    var fields = std.mem.tokenizeScalar(u8, line, ' ');
    while (fields.next()) |f| {
        const cp = try std.fmt.parseInt(u21, f, 16);
        if (cp >= 0xd800 and cp <= 0xdfff) return null;
        n += try std.unicode.utf8Encode(cp, buffer[n..]);
    }
    return buffer[0..n];
}

fn keyOf(text: []const u8, options: collation.Options, buffer: []u8) ![]const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    try collation.sortKey(&w, text, options);
    return w.buffered();
}

fn conformance(file: []const u8, options: collation.Options) !void {
    var lines = std.mem.splitScalar(u8, file, '\n');
    var buffers: [2][64]u8 = undefined;
    var keys: [2][512]u8 = undefined;
    var previous: ?[]const u8 = null;
    var previous_key: []const u8 = &.{};
    var which: usize = 0;
    var checked: usize = 0;
    var skipped: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        const text = try utf8Of(line, &buffers[which]) orelse {
            skipped += 1;
            continue;
        };
        const key = try keyOf(text, options, &keys[which]);
        if (previous) |p| {
            // In order at the test's levels (lines equal there are in no
            // particular order), and the sort keys in the same order.
            const order = collation.compare(p, text, options);
            if (order == .gt) {
                std.debug.print("out of order: {x} then {x}\n", .{ p, text });
                return error.TestUnexpectedResult;
            }
            try std.testing.expectEqual(order, std.mem.order(u8, previous_key, key));
            checked += 1;
        }
        previous = text;
        previous_key = key;
        which ^= 1;
    }
    try std.testing.expectEqual(@as(usize, 30), skipped);
    try std.testing.expect(checked > 200_000);
}

test "CollationTest_CLDR_NON_IGNORABLE.txt: every line sorts after the one before" {
    try conformance(ucd.collation_test_non_ignorable, .{ .strength = .tertiary });
}

test "CollationTest_CLDR_SHIFTED.txt: every line sorts after the one before" {
    try conformance(ucd.collation_test_shifted, .{ .strength = .quaternary, .alternate = .shifted });
}

/// The interop strings: `count` of them, each of 0 to 10 code points of
/// `alphabet`, drawn by splitmix64 from `seed`, as ICU4C's harness draws them.
fn interopStrings(gpa: std.mem.Allocator, seed: u64, count: usize, alphabet: []const u21) ![][]const u8 {
    var state = seed;
    const strings = try gpa.alloc([]const u8, count);
    for (strings) |*s| {
        var text: std.ArrayList(u8) = .empty;
        for (0..below(&state, 11)) |_| {
            var b: [4]u8 = undefined;
            try text.appendSlice(gpa, b[0..try std.unicode.utf8Encode(alphabet[below(&state, alphabet.len)], &b)]);
        }
        s.* = try text.toOwnedSlice(gpa);
    }
    return strings;
}

/// The next number, under `n`.
fn below(state: *u64, n: usize) usize {
    return @intCast(splitmix(state) % n);
}

fn splitmix(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
    return z ^ (z >> 31);
}

/// The options an interop line names: strength, alternate, case first,
/// case level, numeric.
fn interopOptions(fields: *std.mem.TokenIterator(u8, .scalar)) !collation.Options {
    return .{
        .strength = std.meta.stringToEnum(collation.Strength, fields.next().?) orelse return error.BadLine,
        .alternate = if (std.mem.eql(u8, fields.next().?, "shifted")) .shifted else .non_ignorable,
        .case_first = std.meta.stringToEnum(@FieldType(collation.Options, "case_first"), fields.next().?) orelse return error.BadLine,
        .case_level = std.mem.eql(u8, fields.next().?, "case-level"),
        .numeric = std.mem.eql(u8, fields.next().?, "numeric"),
    };
}

/// The SHA-256 of the strings' order under `options`, as the harness takes
/// it: each index, each run of equal strings ascending and followed by
/// 0xffffffff, little-endian u32s.
fn orderDigest(strings: []const []const u8, order: []u32, options: collation.Options) [32]u8 {
    for (order, 0..) |*o, i| o.* = @intCast(i);
    const By = struct {
        strings: []const []const u8,
        options: collation.Options,
        fn less(by: @This(), a: u32, b: u32) bool {
            return switch (collation.compare(by.strings[a], by.strings[b], by.options)) {
                .lt => true,
                .gt => false,
                .eq => a < b,
            };
        }
    };
    std.mem.sort(u32, order, By{ .strings = strings, .options = options }, By.less);
    var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (order, 0..) |o, i| {
        hash.update(&std.mem.toBytes(std.mem.nativeToLittle(u32, o)));
        if (i + 1 == order.len or collation.compare(strings[o], strings[order[i + 1]], options) != .eq)
            hash.update(&std.mem.toBytes(std.mem.nativeToLittle(u32, 0xffffffff)));
    }
    return hash.finalResult();
}

test "every option set orders the interop strings as ICU4C's root collator does" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var lines = std.mem.tokenizeScalar(u8, ucd.collation_icu4c_digests, '\n');
    var seed: u64 = 0;
    var count: usize = 0;
    var alphabet: std.ArrayList(u21) = .empty;
    var strings: [][]const u8 = &.{};
    var order: []u32 = &.{};
    var checked: usize = 0;
    var differ: usize = 0;
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        const first = fields.next().?;
        if (std.mem.eql(u8, first, "seed")) {
            seed = try std.fmt.parseInt(u64, fields.next().?, 10);
        } else if (std.mem.eql(u8, first, "count")) {
            count = try std.fmt.parseInt(usize, fields.next().?, 10);
        } else if (std.mem.eql(u8, first, "alphabet")) {
            while (fields.next()) |f| try alphabet.append(gpa, try std.fmt.parseInt(u21, f, 16));
        } else if (std.mem.eql(u8, first, "strings")) {
            strings = try interopStrings(gpa, seed, count, alphabet.items);
            order = try gpa.alloc(u32, count);
            var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
            for (strings) |s| {
                hash.update(s);
                hash.update("\xff");
            }
            try std.testing.expectEqualStrings(fields.next().?, &std.fmt.bytesToHex(hash.finalResult(), .lower));
        } else {
            fields = std.mem.tokenizeScalar(u8, line, ' ');
            const options = try interopOptions(&fields);
            const digest = std.fmt.bytesToHex(orderDigest(strings, order, options), .lower);
            if (!std.mem.eql(u8, fields.next().?, &digest)) {
                std.debug.print("differs from ICU4C: {s}\n", .{line[0 .. line.len - 65]});
                differ += 1;
            }
            checked += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 120), checked);
    try std.testing.expectEqual(@as(usize, 0), differ);
}

const shakedown = @import("shakedown");
const grapheme = @import("../grapheme.zig");
const normalize = @import("../normalize.zig");
const gen = shakedown.gen;

/// Code points collation treats specially: letters in both cases, accents
/// (also ones that block or extend a contraction), contraction starters,
/// digits of several scripts, spaces and punctuation (variable), symbols,
/// ignorables, Han and Tangut (implicit weights), unassigned, U+FFFE.
const interesting = [_]u21{
    'a',    'A',    'b',    'B',    'e',     'z',    0xe9,   0xc9,    0x301,   0x300,   0x308,   0x323,  0x334,
    0x418,  0x438,  0x306,  0xe40,  0xe01,   0xfb2,  0xf71,  0xf80,   0x1b05,  0x1b35,  '0',     '1',    '7',
    '9',    0x661,  0x966,  0xff11, 0x1d7ce, 0x2070, ' ',    '-',     '\'',    '.',     '!',     '$',    '+',
    0x1,    0xad,   0x200b, 0x4e00, 0x9fa5,  0xf900, 0x3400, 0x20000, 0x17000, 0x18d00, 0x1b170, 0xe000, 0x50000,
    0xfffe, 0xfffd, 0xac00, 0x1100, 0x1161,  0x3042, 0x30a2, 0x3041,  0xff71,  0x5d0,   0x5d1,   0x591,
};

fn generated(case: *shakedown.Case) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (0..gen.intRange(case.source, usize, 0, 12)) |_| {
        var buffer: [4]u8 = undefined;
        const cp = if (gen.intRange(case.source, u8, 0, 9) == 0)
            gen.intRange(case.source, u21, 0, 0x10ffff)
        else
            gen.oneOf(case.source, u21, &interesting);
        if (cp >= 0xd800 and cp <= 0xdfff) continue;
        try out.appendSlice(case.gpa, buffer[0..try std.unicode.utf8Encode(cp, &buffer)]);
    }
    return out.items;
}

fn optionsOf(case: *shakedown.Case) collation.Options {
    return .{
        .strength = gen.oneOf(case.source, collation.Strength, std.enums.values(collation.Strength)),
        .alternate = if (gen.boolean(case.source)) .shifted else .non_ignorable,
        .case_first = gen.oneOf(case.source, @FieldType(collation.Options, "case_first"), &.{ .off, .upper, .lower }),
        .case_level = gen.boolean(case.source),
        .numeric = gen.boolean(case.source),
        .backwards = gen.boolean(case.source),
    };
}

test "accents weigh from the end of a text under backwards, however long it is" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const o: collation.Options = .{ .strength = .secondary, .backwards = true };
    // Without it the first accent decides, with it the last.
    const forward = [_][]const u8{ "cote", "cot\u{e9}", "c\u{f4}te", "c\u{f4}t\u{e9}" };
    const backward = [_][]const u8{ "cote", "c\u{f4}te", "cot\u{e9}", "c\u{f4}t\u{e9}" };
    for (forward[0..3], forward[1..]) |a, b| try std.testing.expectEqual(std.math.Order.lt, collation.compare(a, b, .{}));
    for (backward[0..3], backward[1..]) |a, b| try std.testing.expectEqual(std.math.Order.lt, collation.compare(a, b, o));
    // Texts of many times the weights a key's writer holds at once, with an
    // accent on one letter: the later the accent, the greater.
    var previous: ?[]const u8 = null;
    var key: ?[]const u8 = null;
    for ([_]usize{ 0, 1, 63, 64, 65, 127, 200, 499, 999 }) |accented| {
        var text: std.ArrayList(u8) = .empty;
        for (0..1000) |i| try text.appendSlice(gpa, if (i == accented) "e\u{301}" else "e");
        var written: std.Io.Writer.Allocating = .init(gpa);
        try collation.sortKey(&written.writer, text.items, o);
        if (previous) |p| {
            try std.testing.expectEqual(std.math.Order.lt, collation.compare(p, text.items, o));
            try std.testing.expectEqual(std.math.Order.lt, std.mem.order(u8, key.?, written.written()));
        }
        previous = text.items;
        key = written.written();
    }
}

/// The matches of `needle` in `text`, joined by "|".
fn expectMatches(want: []const u8, text: []const u8, needle: []const u8, o: collation.Options) !void {
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    var it = collation.matches(text, needle, o);
    var first = true;
    while (it.next()) |span| {
        if (!first) try w.writeByte('|');
        first = false;
        try w.writeAll(span.of(text));
    }
    try std.testing.expectEqualStrings(want, w.buffered());
}

test "finding without case, without accents, and exactly" {
    const text = "R\u{e9}sum\u{e9}, resume, RE\u{301}SUME\u{301}";
    try expectMatches("R\u{e9}sum\u{e9}|resume|RE\u{301}SUME\u{301}", text, "resume", .{ .strength = .primary });
    try expectMatches("R\u{e9}sum\u{e9}|RE\u{301}SUME\u{301}", text, "r\u{e9}sum\u{e9}", .{ .strength = .secondary });
    try expectMatches("resume", text, "resume", .{ .strength = .primary, .case_level = true });
    try expectMatches("resume", text, "resume", .{});
    // Canonically equivalent forms are the same.
    try expectMatches("\u{e9}|\u{e9}", text, "e\u{301}", .{ .strength = .identical });
    try expectMatches("RE\u{301}SUME\u{301}", text, "RESUME", .{ .strength = .primary, .case_level = true });
    try std.testing.expectEqualStrings("resume", collation.find(text, "resume", .{}).?.of(text));
    try std.testing.expect(collation.find(text, "resumes", .{ .strength = .primary }) == null);
}

test "a match is whole clusters, and none lies across another" {
    try expectMatches("\u{df}|ss", "Stra\u{df}e, Strasse", "ss", .{ .strength = .primary });
    try expectMatches("", "Stra\u{df}e", "s", .{ .strength = .primary, .case_level = true });
    try expectMatches("aa|aa", "aaaaa", "aa", .{});
    // An accent is no part to find a letter without, where accents count.
    try expectMatches("", "e\u{301}", "e", .{ .strength = .secondary });
    try expectMatches("e\u{301}", "e\u{301}", "e", .{ .strength = .primary });
}

test "what has no weight is passed over inside a match, and never begins or ends one" {
    const o: collation.Options = .{ .strength = .primary, .alternate = .shifted };
    try expectMatches("co-op|co op|coop", "-co-op- co op  coop.", "coop", o);
    try expectMatches("co\u{ad}op", "\u{ad}co\u{ad}op\u{ad}", "coop", .{});
    try expectMatches("co\u{ad}op", "co\u{ad}op coop", "co\u{ad}op", .{ .strength = .identical });
    for ([_][]const u8{ "", "\u{ad}" }) |nothing| try expectMatches("", "a\u{ad}b", nothing, .{});
    try expectMatches("", "a - b", "-", o);
    try expectMatches("", "", "a", .{});
}

test "numbers and contractions are found by their parts" {
    try expectMatches("1", "210", "1", .{ .numeric = true });
    // Thai sorts a vowel written before its consonant after it.
    try expectMatches("\u{e01}", "\u{e40}\u{e01}", "\u{e01}", .{});
    try expectMatches("\u{e40}", "\u{e40}\u{e01}", "\u{e40}", .{});
}

/// Pieces no contraction crosses, so that a part of a text weighs as `compare`
/// weighs it.
const searched = [_][]const u8{ "a", "A", "\u{e1}", "a\u{301}", "s", "S", "\u{df}", "-", " ", "\u{ad}", "1", "\u{4e00}", "\xff" };

/// Where the first match from `from` on lies, by asking `compare` of every
/// part of the text that is whole clusters.
fn firstEqual(text: []const u8, from: usize, needle: []const u8, o: collation.Options) ?[2]usize {
    if (collation.compare(needle, "", o) == .eq) return null;
    var starts: grapheme.Iterator(.{}) = .init(text[from..]);
    while (starts.nextSpan()) |s| {
        const start = from + s.start.raw();
        if (collation.compare(text[start .. from + s.end.raw()], "", o) == .eq) continue;
        var ends: grapheme.Iterator(.{}) = .init(text[start..]);
        while (ends.nextSpan()) |e| {
            const end = start + e.end.raw();
            if (collation.compare(text[start..end], needle, o) == .eq) return .{ start, end };
        }
    }
    return null;
}

fn findsWhatCompares(_: void, case: *shakedown.Case) anyerror!void {
    var o = optionsOf(case);
    var text: std.ArrayList(u8) = .empty;
    for (0..gen.intRange(case.source, usize, 0, 12)) |_| try text.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &searched));
    var needle: std.ArrayList(u8) = .empty;
    for (0..gen.intRange(case.source, usize, 0, 3)) |_| try needle.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &searched));
    case.note("text: {any}\nneedle: {any}", .{ text.items, needle.items });
    var it = collation.matches(text.items, needle.items, o);
    // How numbers and accents sort has no part in finding.
    o.numeric = false;
    o.backwards = false;
    var from: usize = 0;
    while (firstEqual(text.items, from, needle.items, o)) |want| {
        const got = it.next() orelse return error.TestExpectedMatch;
        try std.testing.expectEqual(want[0], got.start.raw());
        try std.testing.expectEqual(want[1], got.end.raw());
        from = want[1];
    }
    try std.testing.expect(it.next() == null);
}

test "what is found is what compare calls equal, the first and shortest" {
    try shakedown.check(std.testing.allocator, {}, findsWhatCompares, .{ .cases = 2000 });
}

fn keysAgree(_: void, case: *shakedown.Case) anyerror!void {
    const o = optionsOf(case);
    const a = try generated(case);
    const b = try generated(case);
    var ka: std.Io.Writer.Allocating = .init(case.gpa);
    var kb: std.Io.Writer.Allocating = .init(case.gpa);
    try collation.sortKey(&ka.writer, a, o);
    try collation.sortKey(&kb.writer, b, o);
    const order = collation.compare(a, b, o);
    try std.testing.expectEqual(order, std.mem.order(u8, ka.written(), kb.written()));
    try std.testing.expectEqual(order.invert(), collation.compare(b, a, o));
    // A level decides only where every level before it was equal.
    var weaker = o;
    weaker.strength = .primary;
    weaker.case_level = false;
    const first = collation.compare(a, b, weaker);
    if (first != .eq) try std.testing.expectEqual(first, order);
}

test "sort keys order texts as compare does, under any options, and a level decides only after those before it" {
    try shakedown.check(std.testing.allocator, {}, keysAgree, .{ .cases = 3000 });
}

fn equivalent(_: void, case: *shakedown.Case) anyerror!void {
    const o = optionsOf(case);
    const a = try generated(case);
    var nfc: std.Io.Writer.Allocating = .init(case.gpa);
    try normalize.write(&nfc.writer, .nfc, a);
    // Canonically equivalent texts are equal at every strength.
    try std.testing.expectEqual(std.math.Order.eq, collation.compare(a, nfc.written(), o));
}

test "canonically equivalent texts compare equal at every strength" {
    try shakedown.check(std.testing.allocator, {}, equivalent, .{ .cases = 2000 });
}

fn numbers(_: void, case: *shakedown.Case) anyerror!void {
    const x = gen.int(case.source, u64);
    const y = if (gen.boolean(case.source)) x else gen.int(case.source, u64);
    var buffers: [2][64]u8 = undefined;
    var texts: [2][]const u8 = undefined;
    for ([_]u64{ x, y }, 0..) |v, k| {
        // With leading zeros, in ASCII or Arabic-Indic digits, before and after letters.
        const zeros = gen.intRange(case.source, usize, 0, 3);
        var w: std.Io.Writer = .fixed(&buffers[k]);
        try w.writeAll("p");
        for (0..zeros) |_| try w.writeByte('0');
        var digits: [20]u8 = undefined;
        const decimal = try std.mem.print(&digits, "{d}", .{v});
        const arabic = gen.boolean(case.source);
        for (decimal) |c| if (arabic) {
            var b: [2]u8 = undefined;
            _ = try std.unicode.utf8Encode(0x660 + @as(u21, c - '0'), &b);
            try w.writeAll(&b);
        } else try w.writeByte(c);
        try w.writeAll("q");
        texts[k] = w.buffered();
    }
    try std.testing.expectEqual(std.math.order(x, y), collation.compare(texts[0], texts[1], .{ .strength = .primary, .numeric = true }));
}

test "under numeric, runs of digits order as the numbers they write, leading zeros and script aside" {
    try shakedown.check(std.testing.allocator, {}, numbers, .{ .cases = 2000 });
}

/// `head`, then `count` of `digit`, then `tail`.
fn longNumber(gpa: std.mem.Allocator, head: []const u8, digit: u8, count: usize, tail: []const u8) ![]const u8 {
    const middle = try gpa.alloc(u8, count);
    @memset(middle, digit);
    return std.mem.concat(gpa, u8, &.{ head, middle, tail });
}

test "under numeric, numbers of any length order by their digits" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    // Each less than the next, on both sides of 2 to the 16 digits.
    const ascending = [_][]const u8{
        try longNumber(gpa, "", '9', 65_533, ""),
        try longNumber(gpa, "", '1', 65_534, ""),
        try longNumber(gpa, "", '9', 65_534, ""),
        try longNumber(gpa, "1", '0', 65_534, ""),
        try longNumber(gpa, "", '1', 65_534, "5"),
        try longNumber(gpa, "", '1', 65_534, "05"),
        try longNumber(gpa, "", '1', 65_534, "06"),
        try longNumber(gpa, "", '9', 65_536, ""),
        try longNumber(gpa, "1", '0', 65_536, ""),
        try longNumber(gpa, "1", '0', 100_000, "x"),
        try longNumber(gpa, "1", '0', 99_999, "1"),
    };
    const o: collation.Options = .{ .strength = .primary, .numeric = true };
    var previous: ?[]const u8 = null;
    for (ascending, 0..) |text, i| {
        var key: std.Io.Writer.Allocating = .init(gpa);
        try collation.sortKey(&key.writer, text, o);
        if (previous) |before| {
            try std.testing.expectEqual(std.math.Order.lt, collation.compare(ascending[i - 1], text, o));
            try std.testing.expectEqual(std.math.Order.lt, std.mem.order(u8, before, key.written()));
        }
        previous = key.written();
        // Leading zeros count for nothing.
        const padded = try std.mem.concat(gpa, u8, &.{ "00", text });
        try std.testing.expectEqual(std.math.Order.eq, collation.compare(padded, text, o));
    }
}

/// What the elements of a text can reach across: letters and the marks they
/// contract with, contractions of other scripts, variables, digits,
/// ignorables, and sequences that are not UTF-8.
const beginnings = [_][]const u8{ "a", "B", "l", "L", "\u{b7}", "-", " ", "0", "12", "\u{661}", "\u{301}", "\u{323}", "\u{e40}", "\u{e01}", "\u{fb2}", "\u{f71}", "\u{f80}", "\u{ad}", "\u{4e00}", "\u{ac00}", "\xff", "\xe2\x82" };

fn appendPieces(case: *shakedown.Case, out: *std.ArrayList(u8), most: usize) !void {
    for (0..gen.intRange(case.source, usize, 0, most)) |_| try out.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &beginnings));
}

fn sharedBeginnings(_: void, case: *shakedown.Case) anyerror!void {
    const o = optionsOf(case);
    var a: std.ArrayList(u8) = .empty;
    try appendPieces(case, &a, 10);
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(case.gpa, a.items);
    try appendPieces(case, &a, 4);
    try appendPieces(case, &b, 4);
    case.note("a: {any}\nb: {any}", .{ a.items, b.items });
    var ka: std.Io.Writer.Allocating = .init(case.gpa);
    var kb: std.Io.Writer.Allocating = .init(case.gpa);
    try collation.sortKey(&ka.writer, a.items, o);
    try collation.sortKey(&kb.writer, b.items, o);
    try std.testing.expectEqual(std.mem.order(u8, ka.written(), kb.written()), collation.compare(a.items, b.items, o));
}

test "texts that begin alike compare as their whole sort keys do, under any options" {
    try shakedown.check(std.testing.allocator, {}, sharedBeginnings, .{ .cases = 4000 });
}

test "no contraction holds ASCII past its first code point" {
    for (@import("../data.zig").collation.contractions) |c| {
        for (c[0][0..c[1]]) |cp| try std.testing.expect(cp >= 0x80);
    }
}

const Count = @import("count.zig").Count;

test "comparing reads nothing of equal texts, and of a long shared beginning only its end" {
    const a: [1000]u8 = @splat('a');
    var b = a;
    var classes: Count = .{ .point = "combining_class" };
    for (std.enums.values(collation.Strength)) |strength| {
        b[b.len - 1] = 'a';
        try classes.start();
        const same = collation.compare(&a, &b, .{ .strength = strength });
        try std.testing.expectEqual(@as(usize, 0), classes.stop());
        try std.testing.expectEqual(std.math.Order.eq, same);
        // Each of 1,000 letters, twice at least, were the texts read whole.
        b[b.len - 1] = 'b';
        try classes.start();
        const order = collation.compare(&a, &b, .{ .strength = strength });
        const read = classes.stop();
        try std.testing.expect(read > 0 and read <= 16);
        try std.testing.expectEqual(std.math.Order.lt, order);
    }
}

test "options do what they say on a few texts" {
    const order = collation.compare;
    try std.testing.expectEqual(std.math.Order.lt, order("a", "A", .{}));
    try std.testing.expectEqual(std.math.Order.gt, order("a", "A", .{ .case_first = .upper }));
    try std.testing.expectEqual(std.math.Order.eq, order("a", "A", .{ .strength = .secondary }));
    try std.testing.expectEqual(std.math.Order.lt, order("a", "A", .{ .strength = .primary, .case_level = true }));
    try std.testing.expectEqual(std.math.Order.lt, order("cote", "c\u{f4}te", .{}));
    try std.testing.expectEqual(std.math.Order.eq, order("cote", "c\u{f4}te", .{ .strength = .primary }));
    try std.testing.expectEqual(std.math.Order.lt, order("a10", "a9", .{}));
    try std.testing.expectEqual(std.math.Order.gt, order("a10", "a9", .{ .numeric = true }));
    try std.testing.expectEqual(std.math.Order.lt, order("a9", "a10", .{ .numeric = true }));
    // Shifted sets punctuation aside: "di-silva" sorts with "disilva".
    try std.testing.expectEqual(std.math.Order.lt, order("di-silva", "dis", .{}));
    try std.testing.expectEqual(std.math.Order.gt, order("di-silva", "dis", .{ .alternate = .shifted }));
    try std.testing.expectEqual(std.math.Order.eq, order("di-silva", "disilva", .{ .alternate = .shifted }));
    try std.testing.expectEqual(std.math.Order.lt, order("di-silva", "disilva", .{ .alternate = .shifted, .strength = .quaternary }));
    // Canonical equivalents are equal even at the identical level.
    try std.testing.expectEqual(std.math.Order.eq, order("\u{e9}", "e\u{301}", .{ .strength = .identical }));
    try std.testing.expectEqual(std.math.Order.lt, order("\u{4e00}", "\u{4e01}", .{}));
}
