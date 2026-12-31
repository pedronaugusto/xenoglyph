//! The character names against extracted/DerivedName.txt, UnicodeData.txt and NameAliases.txt, for
//! every code point and both ways.
const std = @import("std");
const shakedown = @import("shakedown");
const ucd = @import("ucd");
const names = @import("../names.zig");

const gpa = std.testing.allocator;
const all = 0x110000;

fn data(raw: []const u8) ?[]const u8 {
    const text = std.mem.trim(u8, raw[0 .. std.mem.findScalar(u8, raw, '#') orelse raw.len], " \t\r");
    return if (text.len == 0) null else text;
}

/// `name` as someone might type it: lower case, words joined by underscores, and medial hyphens
/// left out where that is allowed.
fn typed(out: *names.Buffer, name: []const u8) []const u8 {
    var len: usize = 0;
    for (name, 0..) |c, i| {
        const medial = c == '-' and i > 0 and i + 1 < name.len and name[i - 1] != ' ' and name[i + 1] != ' ';
        if (medial and !std.mem.eql(u8, name, "HANGUL JUNGSEONG O-E")) continue;
        out[len] = if (c == ' ') '_' else std.ascii.toLower(c);
        len += 1;
    }
    return out[0..len];
}

fn expectFound(cp: u21, name: []const u8) !void {
    try std.testing.expectEqual(cp, names.find(name, .exact) orelse return error.NameNotFound);
    var room: names.Buffer = undefined;
    try std.testing.expectEqual(cp, names.find(typed(&room, name), .loose) orelse return error.NameNotFound);
}

test "every code point's name is DerivedName.txt's, and the name finds the code point" {
    const named = try gpa.alloc(bool, all);
    defer gpa.free(named);
    @memset(named, false);
    var longest: usize = 0;
    var it = std.mem.splitScalar(u8, ucd.derived_name, '\n');
    while (it.next()) |raw| {
        const line = data(raw) orelse continue;
        const semicolon = std.mem.findScalar(u8, line, ';').?;
        const range = std.mem.trim(u8, line[0..semicolon], " ");
        const pattern = std.mem.trim(u8, line[semicolon + 1 ..], " ");
        const dots = std.mem.find(u8, range, "..");
        const first = try std.fmt.parseInt(u21, range[0 .. dots orelse range.len], 16);
        const last = if (dots) |d| try std.fmt.parseInt(u21, range[d + 2 ..], 16) else first;
        for (first..@as(usize, last) + 1) |i| {
            const cp: u21 = @intCast(i);
            var hex: [8]u8 = undefined;
            var room: [128]u8 = undefined;
            const want = if (std.mem.endsWith(u8, pattern, "*"))
                try std.mem.print(&room, "{s}{s}", .{ pattern[0 .. pattern.len - 1], try std.mem.print(&hex, "{X:0>4}", .{cp}) })
            else
                pattern;
            var buffer: names.Buffer = undefined;
            try std.testing.expectEqualStrings(want, names.of(cp, &buffer) orelse return error.NameNotFound);
            try expectFound(cp, want);
            named[cp] = true;
            longest = @max(longest, want.len);
        }
    }
    try std.testing.expectEqual(names.max_len, longest);
    for (named, 0..) |has, cp| {
        var buffer: names.Buffer = undefined;
        if (!has) try std.testing.expectEqual(null, names.of(@intCast(cp), &buffer));
    }
}

test "every name in UnicodeData.txt is the name given" {
    var it = std.mem.splitScalar(u8, ucd.unicode_data, '\n');
    var count: usize = 0;
    while (it.next()) |raw| {
        if (raw.len == 0) continue;
        var fields = std.mem.splitScalar(u8, raw, ';');
        const cp = try std.fmt.parseInt(u21, fields.next().?, 16);
        const want = fields.next().?;
        // `<control>`, and the ends of a range.
        if (want[0] == '<') continue;
        var buffer: names.Buffer = undefined;
        try std.testing.expectEqualStrings(want, names.of(cp, &buffer) orelse return error.NameNotFound);
        count += 1;
    }
    try std.testing.expect(count > 30_000);
}

test "every alias of NameAliases.txt is one of its code point's, and finds it" {
    var it = std.mem.splitScalar(u8, ucd.name_aliases, '\n');
    var count: usize = 0;
    var last: ?u21 = null;
    var nth: usize = 0;
    while (it.next()) |raw| {
        const line = data(raw) orelse continue;
        var fields = std.mem.splitScalar(u8, line, ';');
        const cp = try std.fmt.parseInt(u21, fields.next().?, 16);
        nth = if (last == cp) nth + 1 else 0;
        last = cp;
        const alias = names.aliases(cp)[nth];
        try std.testing.expectEqualStrings(fields.next().?, alias.name);
        try std.testing.expectEqualStrings(fields.next().?, @tagName(alias.kind));
        try expectFound(cp, alias.name);
        count += 1;
    }
    var given: usize = 0;
    for (0..all) |cp| given += names.aliases(@intCast(cp)).len;
    try std.testing.expectEqual(count, given);
}

/// What names are made of, and the words that begin the names a rule makes.
const parts = [_][]const u8{ "A", "E", "O", "W", "Y", "G", "GG", "N", "H", "0", "4", "F", " ", "-", "_", "LATIN SMALL LETTER ", "HANGUL SYLLABLE ", "CJK UNIFIED IDEOGRAPH-", "TANGUT IDEOGRAPH-", "HANGUL JUNGSEONG O", "\xff", "\x00" };

fn findsWhatFolds(_: void, case: *shakedown.Case) !void {
    var text: std.ArrayList(u8) = .empty;
    for (0..shakedown.gen.intRange(case.source, u8, 0, 7)) |_| {
        try text.appendSlice(case.gpa, shakedown.gen.oneOf(case.source, []const u8, &parts));
    }
    const cp = names.find(text.items, .loose) orelse {
        try std.testing.expectEqual(null, names.find(text.items, .exact));
        return;
    };
    // The code point's own name finds it too, or it has none and an alias did.
    var buffer: names.Buffer = undefined;
    if (names.of(cp, &buffer)) |name| {
        try std.testing.expectEqual(cp, names.find(name, .loose));
    } else try std.testing.expect(names.aliases(cp).len != 0);
    if (names.find(text.items, .exact)) |exact| try std.testing.expectEqual(cp, exact);
}

test "any text finds nothing, or a code point that its name finds" {
    try shakedown.check(gpa, {}, findsWhatFolds, .{ .cases = 5000 });
}
