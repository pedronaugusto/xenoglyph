//! Encodings against the WHATWG Encoding Standard's data and encoding_rs:
//! encoding_rs's vectors (generated from the standard's indexes) byte for
//! byte both ways, every label of encodings.json, the single-byte tables
//! and CP437, BOM sniffing and error modes, and streaming in pieces of any
//! size giving what one piece gives; and against encoding_rs over every input
//! of one and two bytes (and the longer ones each decoder reads) and every
//! scalar, by digests of encoding_rs's output (ucd/whatwg/encoding_rs/digests.txt).
const std = @import("std");
const ucd = @import("ucd");
const shake = @import("shakedown");
const encoding = @import("../encoding.zig");
const Encoding = encoding.Encoding;

fn decodeAll(gpa: std.mem.Allocator, e: Encoding, bytes: []const u8, options: encoding.DecodeOptions) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    _ = try encoding.decode(&out.writer, e, bytes, options);
    return out.toOwnedSlice();
}

fn encodeAll(gpa: std.mem.Allocator, e: Encoding, text: []const u8, options: encoding.EncodeOptions) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try encoding.encode(&out.writer, e, text, options);
    return out.toOwnedSlice();
}

fn expectSame(want: []const u8, got: []const u8, what: []const u8) !void {
    if (std.mem.eql(u8, want, got)) return;
    const at = std.mem.findDiff(u8, want, got) orelse @min(want.len, got.len);
    std.debug.print("{s}: differ at byte {d} (want {d} bytes, got {d}): want {any} got {any}\n", .{ what, at, want.len, got.len, want[at..@min(at + 12, want.len)], got[at..@min(at + 12, got.len)] });
    return error.TestUnexpectedResult;
}

test "encoding_rs's vectors, byte for byte, both ways" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { Encoding, []const u8, []const u8, ?[]const u8, ?[]const u8, []const u8 }{
        .{ .big5, ucd.encoding_rs_big5_in, ucd.encoding_rs_big5_in_ref, ucd.encoding_rs_big5_out, ucd.encoding_rs_big5_out_ref, "big5" },
        .{ .euc_kr, ucd.encoding_rs_euc_kr_in, ucd.encoding_rs_euc_kr_in_ref, ucd.encoding_rs_euc_kr_out, ucd.encoding_rs_euc_kr_out_ref, "euc_kr" },
        .{ .gb18030, ucd.encoding_rs_gb18030_in, ucd.encoding_rs_gb18030_in_ref, ucd.encoding_rs_gb18030_out, ucd.encoding_rs_gb18030_out_ref, "gb18030" },
        .{ .iso_2022_jp, ucd.encoding_rs_iso_2022_jp_in, ucd.encoding_rs_iso_2022_jp_in_ref, ucd.encoding_rs_iso_2022_jp_out, ucd.encoding_rs_iso_2022_jp_out_ref, "iso_2022_jp" },
        .{ .euc_jp, ucd.encoding_rs_jis0208_in, ucd.encoding_rs_jis0208_in_ref, ucd.encoding_rs_jis0208_out, ucd.encoding_rs_jis0208_out_ref, "jis0208" },
        .{ .euc_jp, ucd.encoding_rs_jis0212_in, ucd.encoding_rs_jis0212_in_ref, null, null, "jis0212" },
        .{ .shift_jis, ucd.encoding_rs_shift_jis_in, ucd.encoding_rs_shift_jis_in_ref, ucd.encoding_rs_shift_jis_out, ucd.encoding_rs_shift_jis_out_ref, "shift_jis" },
    };
    for (cases) |c| {
        const decoded = try decodeAll(gpa, c[0], c[1], .{ .bom = .none });
        defer gpa.free(decoded);
        try expectSame(c[2], decoded, c[5]);
        if (c[3]) |text| {
            const encoded = try encodeAll(gpa, c[0], text, .{ .mode = .fatal });
            defer gpa.free(encoded);
            try expectSame(c[4].?, encoded, c[5]);
        }
    }
}

test "every label of encodings.json names its encoding, whatever its case and surrounding whitespace" {
    const Json = []const struct { encodings: []const struct { labels: []const []const u8, name: []const u8 }, heading: []const u8 };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSliceLeaky(Json, arena.allocator(), ucd.whatwg_encodings, .{});
    var k: usize = 0;
    var count: usize = 0;
    for (parsed) |heading| for (heading.encodings) |e| {
        const want: Encoding = @fromBackingInt(@intCast(k));
        try std.testing.expectEqualStrings(e.name, encoding.name(want));
        for (e.labels) |label| {
            try std.testing.expectEqual(want, encoding.forLabel(label).?);
            var upper: [64]u8 = undefined;
            const shouted = try std.mem.print(&upper, "\t {s}\x0c\n", .{label});
            for (shouted) |*c| c.* = std.ascii.toUpper(c.*);
            try std.testing.expectEqual(want, encoding.forLabel(shouted).?);
            count += 1;
        }
        k += 1;
    };
    try std.testing.expect(count > 200);
    try std.testing.expectEqual(@as(?Encoding, null), encoding.forLabel("utf8 " ++ "x"));
    try std.testing.expectEqual(@as(?Encoding, null), encoding.forLabel("\u{a0}utf-8"));
    // labels() lists the same labels, as many as encodings.json gives.
    try std.testing.expectEqual(count, encoding.labels().len);
}

test "labels() gives each label once, sorted, and forLabel reads each as the encoding it lists" {
    const all = encoding.labels();
    try std.testing.expect(all.len > 200);
    for (all, 0..) |l, i| {
        try std.testing.expectEqual(l.encoding, encoding.forLabel(l.label).?);
        for (l.label) |c| try std.testing.expect(!std.ascii.isUpper(c));
        if (i > 0) try std.testing.expect(std.mem.order(u8, all[i - 1].label, l.label) == .lt);
    }
    // The list is the table itself: asked twice, the same memory.
    try std.testing.expectEqual(all.ptr, encoding.labels().ptr);
}

test "CP437 decodes and encodes every byte, as zip names hold them" {
    const gpa = std.testing.allocator;
    var all: [256]u8 = undefined;
    for (&all, 0..) |*b, i| b.* = @intCast(i);
    const text = try decodeAll(gpa, .cp437, &all, .{ .mode = .fatal, .bom = .none });
    defer gpa.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text[0x80..], "\u{c7}\u{fc}\u{e9}"));
    try std.testing.expect(std.mem.endsWith(u8, text, "\u{25a0}\u{a0}"));
    const back = try encodeAll(gpa, .cp437, text, .{ .mode = .fatal });
    defer gpa.free(back);
    try std.testing.expectEqualSlices(u8, &all, back);
}

test "BOM sniffing, error modes and the replacement encoding" {
    const gpa = std.testing.allocator;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try std.testing.expectEqual(Encoding.utf_16le, try encoding.decode(&out.writer, .windows_1252, "\xff\xfeA\x00", .{}));
    try std.testing.expectEqualStrings("A", out.written());
    out.clearRetainingCapacity();
    try std.testing.expectEqual(Encoding.utf_8, try encoding.decode(&out.writer, .windows_1252, "\xef\xbb\xbf\xc3\xa9", .{ .bom = .utf_8 }));
    try std.testing.expectEqualStrings("\u{e9}", out.written());
    out.clearRetainingCapacity();
    // Without BOM handling a BOM is text.
    _ = try encoding.decode(&out.writer, .utf_8, "\xef\xbb\xbfx", .{ .bom = .none });
    try std.testing.expectEqualStrings("\u{feff}x", out.written());
    out.clearRetainingCapacity();
    var d: encoding.Decoder = .init(.shift_jis, .{ .mode = .fatal });
    try std.testing.expectError(error.Malformed, d.decode(&out.writer, "ab\x81\x20", true));
    try std.testing.expectEqualStrings("ab", out.written());
    try std.testing.expectEqual(@as(u64, 4), d.consumed);
    out.clearRetainingCapacity();
    _ = try encoding.decode(&out.writer, .replacement, "anything", .{});
    try std.testing.expectEqualStrings("\u{fffd}", out.written());
    out.clearRetainingCapacity();
    try encoding.encode(&out.writer, .windows_1252, "\u{3042}!", .{});
    try std.testing.expectEqualStrings("&#12354;!", out.written());
    out.clearRetainingCapacity();
    var e: encoding.Encoder = .init(.iso_8859_2, .{ .mode = .fatal });
    try std.testing.expectError(error.Unmappable, e.encode(&out.writer, "ok\u{3042}", true));
    try std.testing.expectEqual(@as(u21, 0x3042), e.unmappable);
    try std.testing.expectEqualStrings("ok", out.written());
    out.clearRetainingCapacity();
    // ISO-2022-JP writes its references in ASCII, switching back to it.
    try encoding.encode(&out.writer, .iso_2022_jp, "\u{65e5}\u{1f600}", .{});
    try std.testing.expectEqualStrings("\x1b$BF|\x1b(B&#128512;", out.written());
}

/// Decodes `input` in two pieces split at `at`, to its end or to a malformed
/// sequence; returns whether it was one, and how far the decoder says it read.
fn decodeSplit(d: *encoding.Decoder, w: *std.Io.Writer, input: []const u8, at: usize) !struct { malformed: bool, consumed: u64 } {
    for ([_][]const u8{ input[0..at], input[at..] }, 1..) |piece, k| d.decode(w, piece, k == 2) catch |err| switch (err) {
        error.Malformed => return .{ .malformed = true, .consumed = d.consumed },
        error.WriteFailed => |failed| return failed,
    };
    return .{ .malformed = false, .consumed = d.consumed };
}

test "a fatal decoder has read up to the malformed byte, sniffing for a BOM or not" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    // Each starts as a BOM does and is none.
    for (every) |e| for ([_][]const u8{ "\xffab", "\xfeab", "\xefab", "\xef\xbbab", "\xef\xbb\xff" }) |input| for (0..input.len + 1) |at| {
        var plain: encoding.Decoder = .init(e, .{ .mode = .fatal, .bom = .none });
        var sniffing: encoding.Decoder = .init(e, .{ .mode = .fatal, .bom = .sniff });
        const want = try decodeSplit(&plain, &out.writer, input, at);
        try std.testing.expectEqual(want, try decodeSplit(&sniffing, &out.writer, input, at));
    };
    var d: encoding.Decoder = .init(.utf_8, .{ .mode = .fatal });
    out.clearRetainingCapacity();
    try std.testing.expectError(error.Malformed, d.decode(&out.writer, "\xffab", true));
    try std.testing.expectEqual(@as(u64, 1), d.consumed);
    // Given again from there, the rest is read once.
    try d.decode(&out.writer, "ab", true);
    try std.testing.expectEqualStrings("ab", out.written());
    try std.testing.expectEqual(@as(u64, 3), d.consumed);
}

/// Encodes `stream` a piece at a time, the last its end.
fn encodePieces(e: *encoding.Encoder, w: *std.Io.Writer, stream: []const []const u8) encoding.EncodeError!void {
    for (stream, 1..) |piece, k| try e.encode(w, piece, k == stream.len);
}

test "a fatal encoder has read what comes before the code point it stops at, however the input is split" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const cases = [_]struct { Encoding, []const u8, u21 }{
        .{ .windows_1252, "a\u{65e5}b", 0x65e5 },
        .{ .windows_1252, "a\u{1f600}b", 0x1f600 },
        .{ .iso_2022_jp, "a\u{1f600}b", 0x1f600 },
    };
    for (cases) |c| {
        const text = c[1];
        for (0..text.len + 1) |at| {
            out.clearRetainingCapacity();
            var e: encoding.Encoder = .init(c[0], .{ .mode = .fatal });
            try std.testing.expectError(error.Unmappable, encodePieces(&e, &out.writer, &.{ text[0..at], text[at..] }));
            try std.testing.expectEqual(c[2], e.unmappable);
            try std.testing.expectEqual(@as(u64, 1), e.consumed);
            try std.testing.expectEqualStrings("a", out.written());
        }
        // A byte at a time.
        var bytes: [8][]const u8 = undefined;
        for (bytes[0..text.len], 0..) |*piece, k| piece.* = text[k..][0..1];
        var e: encoding.Encoder = .init(c[0], .{ .mode = .fatal });
        try std.testing.expectError(error.Unmappable, encodePieces(&e, &out.writer, bytes[0..text.len]));
        try std.testing.expectEqual(@as(u64, 1), e.consumed);
    }
    // One that encodes, split anywhere, is read whole.
    const text = "a\u{65e5}b";
    for (0..text.len + 1) |at| {
        var e: encoding.Encoder = .init(.shift_jis, .{ .mode = .fatal });
        try encodePieces(&e, &out.writer, &.{ text[0..at], text[at..] });
        try std.testing.expectEqual(@as(u64, text.len), e.consumed);
    }
}

const every = std.enums.values(Encoding);

/// A writer with a buffer of a fixed size that drains into another, as a
/// file's does, with std's default rebase.
const Draining = struct {
    writer: std.Io.Writer,
    to: *std.Io.Writer,

    fn init(to: *std.Io.Writer, buffer: []u8) Draining {
        return .{ .writer = .{ .vtable = &.{ .drain = drain }, .buffer = buffer }, .to = to };
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const d: *Draining = @fieldParentPtr("writer", w);
        try d.to.writeAll(w.buffered());
        w.end = 0;
        for (data[0 .. data.len - 1]) |bytes| try d.to.writeAll(bytes);
        for (0..splat) |_| try d.to.writeAll(data[data.len - 1]);
        return std.Io.Writer.countSplat(data, splat);
    }
};

/// Texts whose UTF-8 runs are shorter and longer than the buffers they are
/// written through, ASCII and not.
fn writerTexts(arena: std.mem.Allocator) ![]const []const u8 {
    const parts = [_]struct { []const u8, usize }{
        .{ "a", 32 }, .{ "a", 64 }, .{ "a", 600 }, .{ "\u{434}", 32 }, .{ "\u{434}", 300 }, .{ "caf\u{e9} \u{65e5}\u{672c} ", 40 },
    };
    const texts = try arena.alloc([]const u8, parts.len);
    for (parts, texts) |part, *text| {
        var out: std.ArrayList(u8) = .empty;
        for (0..part[1]) |_| try out.appendSlice(arena, part[0]);
        text.* = out.items;
    }
    return texts;
}

test "a writer that drains gives the same output whatever the size of its buffer" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buffer: [1024]u8 = undefined;
    for (every) |e| for (try writerTexts(arena)) |text| {
        const encoded = try encodeAll(arena, e, text, .{});
        const decoded = try decodeAll(arena, e, encoded, .{});
        if (e == .utf_8) try std.testing.expectEqualStrings(text, decoded);
        for ([_]usize{ 0, 1, 63, 64, 65, 128, 512, 1023, 1024 }) |size| {
            var out: std.Io.Writer.Allocating = .init(arena);
            var d: Draining = .init(&out.writer, buffer[0..size]);
            try encoding.encode(&d.writer, e, text, .{});
            try d.writer.flush();
            try expectSame(encoded, out.written(), encoding.name(e));
            out.clearRetainingCapacity();
            _ = try encoding.decode(&d.writer, e, encoded, .{});
            try d.writer.flush();
            try expectSame(decoded, out.written(), encoding.name(e));
        }
    };
}

test "a fixed writer takes any output that fits the room left in it, and no more" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (every) |e| for (try writerTexts(arena)) |text| {
        const encoded = try encodeAll(arena, e, text, .{});
        const decoded = try decodeAll(arena, e, encoded, .{});
        // Behind other output, and with room to spare.
        for ([_]usize{ 0, 40 }) |before| for ([_]usize{ 0, 1, 48, 100 }) |spare| {
            var w: std.Io.Writer = .fixed(try arena.alloc(u8, before + encoded.len + spare));
            try w.splatByteAll('#', before);
            try encoding.encode(&w, e, text, .{});
            try expectSame(encoded, w.buffered()[before..], encoding.name(e));
            w = .fixed(try arena.alloc(u8, before + decoded.len + spare));
            try w.splatByteAll('#', before);
            _ = try encoding.decode(&w, e, encoded, .{});
            try expectSame(decoded, w.buffered()[before..], encoding.name(e));
        };
        var short: std.Io.Writer = .fixed(try arena.alloc(u8, decoded.len - 1));
        try std.testing.expectError(error.WriteFailed, encoding.decode(&short, e, encoded, .{}));
        try expectSame(decoded[0 .. decoded.len - 1], short.buffered(), encoding.name(e));
    };
    // A decoder's pieces, one after another into one buffer.
    var buffer: [70]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    var d: encoding.Decoder = .init(.windows_1252, .{});
    for (0..70) |k| try d.decode(&w, "a", k == 69);
    try std.testing.expectEqual(@as(usize, 70), w.buffered().len);
}

fn pieces(_: void, c: *shake.Case) !void {
    const e = shake.gen.oneOf(c.source, Encoding, every);
    // Bytes the decoders treat specially, and arbitrary ones.
    const parts = [_][]const u8{ "a", "\x1b$B", "\x1b(J", "\x1b(I", "\x1b(B", "F|", "\x81", "\x30", "\x81\x30\x81\x30", "\xa1\xa1", "\x8e\xa1", "\x8f\xa1\xa1", "\xfe\xff", "\xff\xfe", "\xef\xbb\xbf", "\xd8\x3d\xde\x00", "\xc3\xa9", "\xe3\x81\x82", "\xf0\x9f\x98\x80", "\xe0\x80", "\x80", "\xff", "\x00", "\x5c", "\x7e" };
    var input: std.ArrayList(u8) = .empty;
    for (0..shake.gen.intRange(c.source, usize, 0, 24)) |_| try input.appendSlice(c.gpa, shake.gen.oneOf(c.source, []const u8, &parts));
    for (0..shake.gen.intRange(c.source, usize, 0, 4)) |_| try input.append(c.gpa, shake.gen.int(c.source, u8));
    const bytes = input.items;
    const bom = shake.gen.oneOf(c.source, @FieldType(encoding.DecodeOptions, "bom"), &.{ .sniff, .utf_8, .none });
    const whole = try decodeAll(c.gpa, e, bytes, .{ .bom = bom });
    // The same input in random pieces decodes the same, written into the
    // writer's own buffer (64 bytes, grown as it fills) where `whole` starts
    // in the decoder's.
    var d: encoding.Decoder = .init(e, .{ .bom = bom });
    var out: std.Io.Writer.Allocating = try .initCapacity(c.gpa, 64);
    var at: usize = 0;
    while (at < bytes.len) {
        const n = shake.gen.intRange(c.source, usize, 0, bytes.len - at);
        try d.decode(&out.writer, bytes[at..][0..n], false);
        at += n;
    }
    try d.decode(&out.writer, "", true);
    try std.testing.expectEqualSlices(u8, whole, out.written());
    // What it decodes to is UTF-8, and encodes, in pieces too, as in one.
    try std.testing.expect(std.unicode.utf8ValidateSlice(whole));
    const enc = encoding.outputEncoding(d.encoding);
    const encoded = try encodeAll(c.gpa, enc, whole, .{});
    var en: encoding.Encoder = .init(enc, .{});
    var out2: std.Io.Writer.Allocating = try .initCapacity(c.gpa, 64);
    at = 0;
    while (at < whole.len) {
        const n = shake.gen.intRange(c.source, usize, 0, whole.len - at);
        try en.encode(&out2.writer, whole[at..][0..n], false);
        at += n;
    }
    try en.encode(&out2.writer, "", true);
    try std.testing.expectEqualSlices(u8, encoded, out2.written());
    // Text with no reference in it decodes back from what it encoded to,
    // where the encoder needed none (html mode leaves `&#` in the text) and
    // kept every scalar: ISO-2022-JP writes half-width katakana full-width.
    if (std.mem.find(u8, encoded, "&#") == null and std.mem.find(u8, whole, "\u{fffd}") == null and
        !(enc == .iso_2022_jp and halfwidthKatakana(whole)))
    {
        const back = try decodeAll(c.gpa, enc, encoded, .{ .bom = .none });
        try std.testing.expectEqualSlices(u8, whole, back);
    }
}

/// Whether `text`, checked UTF-8, holds a half-width katakana, U+FF61 to U+FF9F.
fn halfwidthKatakana(text: []const u8) bool {
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |cp| if (cp >= 0xff61 and cp <= 0xff9f) return true;
    return false;
}

test "well-formed UTF-8 decodes to a writer in one piece, ASCII as any other text" {
    const ascii: [64 * 1024]u8 = @splat('a');
    var accented = ascii;
    accented[0..2].* = "\u{e9}".*;
    accented[accented.len - 2 ..][0..2].* = "\u{e9}".*;
    for ([_][]const u8{ &ascii, &accented }) |text| {
        var counting: shake.CountingWriter = .init(&.{}, .{ .keep = std.testing.allocator });
        defer counting.deinit();
        _ = try encoding.decode(.utf_8, text, &counting.writer, .{ .bom = .none });
        try std.testing.expectEqualStrings(text, counting.written());
        try std.testing.expectEqual(@as(u64, 1), counting.drains);
    }
}

test "a run of UTF-8 longer than the writer's buffer, or than what is left of it, is written whole" {
    var text: [1100]u8 = undefined;
    for (&text, 0..) |*c, i| c.* = 'a' + @as(u8, @intCast(i % 26));
    var buffer: [1000]u8 = undefined;
    for ([_]usize{ 0, 63, 64, 100, 1000 }) |size| for ([_]usize{ 1, 40, 65, 101, 1000, 1024, 1100 }) |len| {
        const run = text[0..len];
        var counting: shake.CountingWriter = .init(buffer[0..size], .{ .keep = std.testing.allocator });
        defer counting.deinit();
        // The second and third find the buffer partly full.
        _ = try encoding.decode(.utf_8, run, &counting.writer, .{ .bom = .none });
        _ = try encoding.decode(.utf_8, run, &counting.writer, .{ .bom = .none });
        try encoding.encode(.utf_8, run, &counting.writer, .{});
        try counting.writer.flush();
        const written = counting.written();
        try std.testing.expectEqual(3 * len, written.len);
        for (0..3) |k| try std.testing.expectEqualStrings(run, written[k * len ..][0..len]);
    };
    // A fixed writer takes what fits it exactly.
    var fixed: std.Io.Writer = .fixed(buffer[0..100]);
    _ = try encoding.decode(.utf_8, text[0..70], &fixed, .{ .bom = .none });
    _ = try encoding.decode(.utf_8, text[70..100], &fixed, .{ .bom = .none });
    try std.testing.expectEqualStrings(text[0..100], fixed.buffered());
}

test "ISO-2022-JP reads half-width katakana and writes it full-width, as the standard's encoder does" {
    const gpa = std.testing.allocator;
    // The nightly's case (seed 1314924917): U+FF9C, encoded, reads back U+30EF.
    const text = try decodeAll(gpa, .iso_2022_jp, "\x1b(I\x5c", .{});
    defer gpa.free(text);
    try std.testing.expectEqualStrings("\u{ff9c}", text);
    const encoded = try encodeAll(gpa, .iso_2022_jp, text, .{});
    defer gpa.free(encoded);
    try std.testing.expectEqualStrings("\x1b$B%o\x1b(B", encoded);
    const back = try decodeAll(gpa, .iso_2022_jp, encoded, .{});
    defer gpa.free(back);
    try std.testing.expectEqualStrings("\u{30ef}", back);
}

test "any input, in pieces of any size, decodes and encodes as in one piece" {
    try shake.check(std.testing.allocator, {}, pieces, .{ .cases = 5000 });
}

/// Calls `f.input(bytes)` with each decoding input for `e`, the set
/// encoding_rs's digests were made from: every input of one and two bytes, and
/// the longer ones each kind of decoder reads.
fn inputs(e: Encoding, f: anytype) !void {
    for (0..256) |a| try f.input(&.{@intCast(a)});
    switch (e) {
        .utf_8, .gbk, .gb18030, .big5, .euc_jp, .iso_2022_jp, .shift_jis, .euc_kr, .utf_16be, .utf_16le => {},
        else => return,
    }
    for (0..256) |a| for (0..256) |b| try f.input(&.{ @intCast(a), @intCast(b) });
    switch (e) {
        .utf_8 => {
            for (0xe0..0xf0) |a| for (0..256) |b| for (0..256) |c| try f.input(&.{ @intCast(a), @intCast(b), @intCast(c) });
            for (0xf0..0xf5) |a| for (0..256) |b| for (0..256) |c| for ([_]u8{ 0x41, 0x80, 0x8f, 0x90, 0xbf, 0xc0 }) |d|
                try f.input(&.{ @intCast(a), @intCast(b), @intCast(c), d });
        },
        .gbk, .gb18030 => for (0x81..0xff) |a| for (0x30..0x3a) |b| {
            for (0x81..0xff) |c| for (0x30..0x3a) |d| try f.input(&.{ @intCast(a), @intCast(b), @intCast(c), @intCast(d) });
            for (0..256) |c| try f.input(&.{ @intCast(a), @intCast(b), @intCast(c) });
        },
        .euc_jp => for (0..256) |b| for (0..256) |c| try f.input(&.{ 0x8f, @intCast(b), @intCast(c) }),
        .iso_2022_jp => {
            const escapes = [_][]const u8{ "\x1b(B", "\x1b(J", "\x1b(I", "\x1b$@", "\x1b$B", "\x1b$(" };
            var v: [8]u8 = undefined;
            for (escapes) |esc| {
                @memcpy(v[0..3], esc);
                for (0..256) |b| {
                    v[3] = @intCast(b);
                    try f.input(v[0..4]);
                    for (0..256) |c| {
                        v[4] = @intCast(c);
                        try f.input(v[0..5]);
                    }
                }
                // Two escapes in a row, and one at the end.
                for (escapes) |second| {
                    @memcpy(v[3..6], second);
                    try f.input(v[0..6]);
                    v[6] = 'a';
                    try f.input(v[0..7]);
                }
            }
            for (0..256) |b| for (0..256) |c| try f.input(&.{ 0x1b, @intCast(b), @intCast(c) });
        },
        .utf_16be, .utf_16le => for ([_]u16{ 0xd800, 0xdab5, 0xdbff, 0xdc00 }) |lead| {
            const endian: std.lang.Endian = if (e == .utf_16be) .big else .little;
            var v: [4]u8 = undefined;
            std.mem.writeInt(u16, v[0..2], lead, endian);
            for (0..0x10000) |unit| {
                std.mem.writeInt(u16, v[2..4], @intCast(unit), endian);
                try f.input(&v);
            }
            for (0..256) |b| {
                v[2] = @intCast(b);
                try f.input(v[0..3]);
            }
        },
        else => {},
    }
}

const Decoded = struct {
    e: Encoding,
    hash: std.crypto.hash.sha2.Sha256 = .init(.{}),
    buffer: [64]u8 = undefined,

    fn input(d: *Decoded, bytes: []const u8) !void {
        var w: std.Io.Writer = .fixed(&d.buffer);
        _ = try encoding.decode(&w, d.e, bytes, .{ .bom = .none });
        d.hash.update(w.buffered());
        d.hash.update("\xff");
    }
};

test "every encoding decodes and encodes as encoding_rs does, over every input of one and two bytes and every scalar" {
    const gpa = std.testing.allocator;
    // Every scalar value, in order, as UTF-8.
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    for (0..0x110000) |cp| {
        if (cp >= 0xd800 and cp <= 0xdfff) continue;
        var b: [4]u8 = undefined;
        try all.appendSlice(gpa, b[0..try std.unicode.utf8Encode(@intCast(cp), &b)]);
    }
    var encoded: std.Io.Writer.Allocating = .init(gpa);
    defer encoded.deinit();
    var lines = std.mem.tokenizeScalar(u8, ucd.encoding_rs_digests, '\n');
    var checked: usize = 0;
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        const e = encoding.forLabel(fields.next().?).?;
        var d: Decoded = .{ .e = e };
        try inputs(e, &d);
        const decode_hex = std.fmt.bytesToHex(d.hash.finalResult(), .lower);
        try std.testing.expectEqualStrings(fields.next().?, &decode_hex);
        const want_encoded = fields.next().?;
        if (encoding.outputEncoding(e) == e) {
            encoded.clearRetainingCapacity();
            try encoding.encode(&encoded.writer, e, all.items, .{});
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(encoded.written(), &digest, .{});
            try std.testing.expectEqualStrings(want_encoded, &std.fmt.bytesToHex(digest, .lower));
        } else try std.testing.expectEqualStrings("-", want_encoded);
        checked += 1;
    }
    try std.testing.expectEqual(@as(usize, 40), checked);
}
