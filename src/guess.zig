//! Which encoding bytes are in, where nothing says so: a file with no byte
//! order mark, the names in an old archive. It is a guess, and says what it
//! rests on: a mark, UTF-16's zero bytes, ISO-2022-JP's escapes and well-formed
//! UTF-8 are strong grounds, and the last, how well the bytes read in each
//! encoding, is as good as the text is long. Where a label is given
//! (`encoding.forLabel`), it is worth more than any of these. Nothing
//! allocates.
const std = @import("std");
const aegis = @import("aegis");
const encodings = @import("encoding.zig");
const properties = @import("properties.zig");
const utf8 = @import("utf8.zig");

const Encoding = encodings.Encoding;

/// What a guess rests on, the strongest first.
pub const Basis = enum {
    /// The bytes begin with the mark of UTF-8, UTF-16LE or UTF-16BE.
    byte_order_mark,
    /// Zero bytes where UTF-16 has them in ASCII characters, in bytes that are
    /// well-formed UTF-16. No other encoding has them in text.
    zero_bytes,
    /// An escape sequence of ISO-2022-JP, in bytes that decode by it.
    escapes,
    /// Every byte is ASCII, and reads the same in UTF-8 and in every
    /// candidate.
    ascii,
    /// The bytes are well-formed UTF-8, which text in another encoding is
    /// only by chance, and the less so the longer it is.
    valid_utf_8,
    /// The bytes read best so: `Guess.rating` says how well.
    reading,
    /// No candidate reads them as text; the encoding is the first candidate.
    nothing,
};

pub const Guess = struct {
    encoding: Encoding,
    basis: Basis,
    /// For `.reading`, how the bytes read in the encoding, in hundredths of
    /// the best there is; 100 for a stronger basis and 0 for `.nothing`. Not a
    /// probability: a short text can read perfectly in the wrong encoding.
    rating: u8,
};

pub const Options = struct {
    /// Whether the bytes are the whole text. If not, a sequence they cut at
    /// the end is no error.
    complete: bool = true,
    /// The encodings to choose from by how the bytes read. Of two that read
    /// alike the first is taken, so whoever knows where a text comes from puts
    /// that place's encodings first. One that ASCII is not itself in is passed
    /// over.
    candidates: []const Encoding = &candidates,
};

/// The candidates where the caller names none: one encoding of each script and
/// family. Those that share most letters with one here are not told from it,
/// so they are left out: windows-1252 stands for the other Latin encodings of
/// western Europe, Turkey, the Baltic and Vietnam.
pub const candidates = [_]Encoding{
    .windows_1252,
    .windows_1250,
    .iso_8859_2,
    .windows_1255,
    .windows_1251,
    .windows_1253,
    .iso_8859_7,
    .euc_kr,
    .gb18030,
    .euc_jp,
    .shift_jis,
    .big5,
    .koi8_u,
    .ibm866,
    .iso_8859_5,
    .x_mac_cyrillic,
    .windows_1256,
    .iso_8859_6,
    .windows_874,
};

/// How many bytes that are not ASCII a candidate is rated on: the first ones,
/// so the work past them is a constant. More tell nothing new.
const most_rated = 4096;

/// The encoding `bytes` are most likely in. The whole is read once for what
/// ends the matter early; the candidates each read it up to `most_rated`
/// bytes that are not ASCII.
pub fn encoding(bytes: []const u8, options: Options) Guess {
    if (marked(bytes)) |e| return .{ .encoding = e, .basis = .byte_order_mark, .rating = 100 };
    if (sixteen(bytes, options.complete)) |e| return .{ .encoding = e, .basis = .zero_bytes, .rating = 100 };
    const ascii = for (bytes) |b| {
        if (b >= 0x80) break false;
    } else true;
    if (ascii) {
        if (escapes(bytes) and decodes(.iso_2022_jp, bytes, options.complete)) return .{ .encoding = .iso_2022_jp, .basis = .escapes, .rating = 100 };
        return .{ .encoding = .utf_8, .basis = .ascii, .rating = 100 };
    }
    // What is left after the well-formed part may be a sequence cut short.
    const tail = bytes[utf8.wellFormed(bytes)..];
    if (tail.len == 0 or (!options.complete and tail.len < 4 and decodes(.utf_8, tail, false)))
        return .{ .encoding = .utf_8, .basis = .valid_utf_8, .rating = 100 };
    return byReading(bytes, options);
}

fn marked(bytes: []const u8) ?Encoding {
    if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) return .utf_8;
    if (std.mem.startsWith(u8, bytes, "\xff\xfe")) return .utf_16le;
    if (std.mem.startsWith(u8, bytes, "\xfe\xff")) return .utf_16be;
    return null;
}

/// UTF-16 by the zero bytes of its ASCII characters: more of them on one side
/// of the pairs than on the other, no U+0000, and no unpaired surrogate.
fn sixteen(bytes: []const u8, complete: bool) ?Encoding {
    if (std.mem.findScalar(u8, bytes, 0) == null) return null;
    var zeros: [2]usize = .{ 0, 0 };
    var at: usize = 0;
    while (bytes.len - at >= 2) : (at += 2) {
        if (bytes[at] == 0 and bytes[at + 1] == 0) return null;
        if (bytes[at] == 0) zeros[0] += 1;
        if (bytes[at + 1] == 0) zeros[1] += 1;
    }
    if (zeros[0] == zeros[1]) return null;
    const e: Encoding = if (zeros[0] > zeros[1]) .utf_16be else .utf_16le;
    return if (decodes(e, bytes, complete)) e else null;
}

/// An escape to another set than ASCII, which ISO-2022-JP has before the first
/// character that is not.
fn escapes(bytes: []const u8) bool {
    for ([_][]const u8{ "\x1b$B", "\x1b$@", "\x1b(J", "\x1b(I" }) |escape| if (std.mem.find(u8, bytes, escape) != null) return true;
    return false;
}

fn decodes(e: Encoding, bytes: []const u8, complete: bool) bool {
    var buffer: [256]u8 = undefined;
    var sink: std.Io.Writer.Discarding = .init(&buffer);
    var decoder: encodings.Decoder = .init(e, .{ .mode = .fatal, .bom = .none });
    decoder.decode(&sink.writer, bytes, complete) catch return false;
    return true;
}

/// Points for how bytes read, over the bytes they are for.
const Rating = struct {
    points: i64 = 0,
    bytes: i64 = 0,

    /// What a byte gets that reads as text should.
    const full = 3;

    fn above(a: Rating, b: Rating) bool {
        return a.points * b.bytes > b.points * a.bytes;
    }

    /// Of a rating above nothing: 1 at least, since 0 says nothing was read.
    fn hundredths(r: Rating) u8 {
        return @intCast(std.math.clamp(@divTrunc(r.points * 100, r.bytes * full), 1, 100));
    }
};

fn byReading(bytes: []const u8, options: Options) Guess {
    var best: ?struct { encoding: Encoding, rating: Rating } = null;
    for (options.candidates) |e| {
        if (!encodings.asciiCompatible(e)) continue;
        const rating = rate(e, bytes, options.complete) orelse continue;
        if (rating.points <= 0) continue;
        if (best) |b| if (!rating.above(b.rating)) continue;
        best = .{ .encoding = e, .rating = rating };
    }
    if (best) |b| return .{ .encoding = b.encoding, .basis = .reading, .rating = b.rating.hundredths() };
    return .{ .encoding = if (options.candidates.len > 0) options.candidates[0] else .utf_8, .basis = .nothing, .rating = 0 };
}

/// How the bytes that are not ASCII read in `e`, or null where they do not
/// decode. There is one at least.
fn rate(e: Encoding, bytes: []const u8, complete: bool) ?Rating {
    var decoder: encodings.Decoder = .init(e, .{ .mode = .fatal, .bom = .none });
    var rating: Rating = .{};
    var letters: Letters = .{};
    const pairs = multibyte(e);
    // The bytes of the character being decoded.
    var raw: [4]u8 = undefined;
    var raw_len: usize = 0;
    for (bytes) |byte| {
        if (raw_len == 0 and byte < 0x80) {
            if (!pairs) rating.points += letters.take(byte);
            continue;
        }
        if (raw_len == 0 and rating.bytes >= most_rated) return rating;
        if (raw_len == raw.len) aegis.assert.never("no encoding has a character of more than four bytes");
        raw[raw_len] = byte;
        raw_len += 1;
        // One character at a time, so its bytes are known; two code points at
        // most (Big5).
        var out: [16]u8 = undefined;
        var w: std.Io.Writer = .fixed(&out);
        decoder.decode(&w, &.{byte}, false) catch return null;
        if (w.buffered().len == 0) continue;
        const cp = utf8.decode(w.buffered()).code_point;
        rating.points += if (pairs) pairPoints(e, raw[0..raw_len], cp) else letters.take(cp);
        rating.bytes += @intCast(raw_len);
        raw_len = 0;
    }
    if (raw_len != 0 and complete) return null;
    if (!pairs) rating.points += letters.take(' ');
    return if (rating.bytes == 0) null else rating;
}

fn multibyte(e: Encoding) bool {
    return switch (e) {
        .euc_kr, .gbk, .gb18030, .euc_jp, .shift_jis, .big5, .utf_8 => true,
        else => false,
    };
}

/// A character of an encoding of more than one byte, by the rows its standard
/// keeps for the common ones: kana, the hangul and the first level of Han.
/// Punctuation is less telling, and the rest is rare.
fn pairPoints(e: Encoding, raw: []const u8, cp: u21) i64 {
    const common = 2 * Rating.full;
    const punctuation = 2;
    switch (properties.generalCategory(cp)) {
        .private_use, .unassigned, .control => return -2 * Rating.full * @as(i64, @intCast(raw.len)),
        else => {},
    }
    if (raw.len == 1) return 1;
    if (raw.len > 2) return 0;
    const lead = raw[0];
    const pair = std.mem.readInt(u16, raw[0..2], .big);
    // The rows of a 94 by 94 set, where trails begin at 0xa1.
    const row = raw[1] >= 0xa1;
    return switch (e) {
        .euc_kr => if (row and lead >= 0xb0 and lead <= 0xc8) common else if (row and (lead == 0xa1 or lead == 0xa3)) punctuation else 0,
        .gbk, .gb18030 => if (row and lead >= 0xb0 and lead <= 0xd7) common else if (row and (lead == 0xa1 or lead == 0xa3)) punctuation else 0,
        .euc_jp => if (lead == 0xa4 or lead == 0xa5 or (lead >= 0xb0 and lead <= 0xcf)) common else if (lead == 0xa1 or lead == 0xa3) punctuation else 0,
        .shift_jis => if ((pair >= 0x829f and pair <= 0x8396) or (pair >= 0x889f and pair <= 0x9872)) common else if (lead == 0x81 or (pair >= 0x824f and pair <= 0x829a)) punctuation else 0,
        .big5 => if (pair >= 0xa440 and pair <= 0xc67e) common else if (pair >= 0xa140 and pair <= 0xa3bf) punctuation else 0,
        else => 0,
    };
}

/// Text in an encoding of single bytes, a character at a time: whether its
/// letters stand together as words do. One script in a word, no capital after
/// a small letter, no symbol against a letter, the marks on letters, and in
/// Hebrew and Greek the letters that end a word at its end alone.
const Letters = struct {
    last: u21 = '\n',
    /// `last` is a letter, or a mark on one.
    in_word: bool = false,

    /// The points of `cp` after what came before. ASCII gets none of its own,
    /// but may take some back from the character before it.
    fn take(l: *Letters, cp: u21) i64 {
        const category = properties.generalCategory(cp);
        const word = category.isLetter() or category.isMark();
        defer {
            l.last = cp;
            l.in_word = word;
        }
        return l.follows(cp, word) + if (cp < 0x80) 0 else l.points(cp, category);
    }

    /// What a character takes from the one before it.
    fn follows(l: *const Letters, cp: u21, word: bool) i64 {
        if (l.last < 0x80) return 0;
        if (word and symbol(l.last)) return -Rating.full;
        if (word and ending(l.last)) return -2 * Rating.full;
        if (!word and notEnding(l.last)) return -2 * Rating.full;
        const joined = word and cp < 0x80 and l.in_word;
        return if (joined and properties.script(l.last) != .latin) -2 * Rating.full else 0;
    }

    fn points(l: *const Letters, cp: u21, category: properties.GeneralCategory) i64 {
        const full = Rating.full;
        switch (category) {
            .control, .unassigned, .private_use => return -2 * full,
            .initial_punctuation, .open_punctuation => return if (l.in_word) -full else full,
            else => {},
        }
        if (category.isMark()) return if (l.in_word and properties.script(l.last) == properties.script(cp)) full else -full;
        if (!category.isLetter()) {
            if (cp == 0xbf or cp == 0xa1) return if (l.in_word) -full else full; // ¿ and ¡ open.
            if (!symbol(cp)) return full;
            if (l.in_word) return -full;
            // Box drawing and blocks are what other letters read as.
            return if (cp >= 0x2500 and cp <= 0x259f) 0 else full;
        }
        const script = properties.script(cp);
        // Letters of one language's alphabet beside Russian's.
        const usual: i64 = if (script == .cyrillic and (cp < 0x410 or cp > 0x44f)) 2 else full;
        if (!l.in_word) return usual;
        if (properties.script(l.last) != script) return -full;
        const capital = category == .uppercase_letter;
        if (capital and properties.generalCategory(l.last) == .lowercase_letter) return -full;
        // Two accented letters together are rare in the Latin script.
        if (script == .latin and l.last >= 0x80) return 1;
        return if (capital) 2 else usual;
    }

    fn symbol(cp: u21) bool {
        return switch (cp) {
            0xa7, 0xb6, 0x2020, 0x2021, 0x2022, 0x2030 => true, // § ¶ † ‡ • ‰, which are punctuation by category.
            else => {
                const category = properties.generalCategory(cp);
                return category.isSymbol() or category.isNumber();
            },
        };
    }

    /// The final forms of Hebrew and Greek.
    fn ending(cp: u21) bool {
        return switch (cp) {
            0x5da, 0x5dd, 0x5df, 0x5e3, 0x5e5, 0x3c2 => true,
            else => false,
        };
    }

    /// The Hebrew letters that have a final form.
    fn notEnding(cp: u21) bool {
        return switch (cp) {
            0x5db, 0x5de, 0x5e0, 0x5e4, 0x5e6 => true,
            else => false,
        };
    }
};
