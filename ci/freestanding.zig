//! Every public call builds for wasm32-freestanding in `bay
//! check-freestanding`: xenoglyph needs no OS and no allocator.
const std = @import("std");
const xenoglyph = @import("xenoglyph");

export fn xenoglyphGraphemes(text: [*]const u8, len: usize) usize {
    const both = xenoglyph.grapheme.count(text[0..len], .{}).add(xenoglyph.grapheme.count(text[0..len], .terminal)) catch return 0;
    return both.raw();
}

export fn xenoglyphWords(text: [*]const u8, len: usize) usize {
    var it = xenoglyph.words(text[0..len]);
    var n: usize = 0;
    while (it.next()) |w| n += @intFromBool(xenoglyph.word.isWordLike(w));
    return n;
}

export fn xenoglyphSentences(text: [*]const u8, len: usize) usize {
    var it = xenoglyph.sentences(text[0..len]);
    var n: usize = 0;
    while (it.nextSpan()) |_| n += 1;
    return n;
}

/// Where the longer of the text's first word and first sentence ends.
export fn xenoglyphFirstBoundary(text: [*]const u8, len: usize) usize {
    const word = xenoglyph.word.boundaryAfter(text[0..len], .fromRaw(0));
    const sentence = xenoglyph.sentence.boundaryAfter(text[0..len], .fromRaw(0));
    return (if (word.compare(sentence) == .gt) word else sentence).raw();
}

/// How many words and sentences there are from the end, and how long the word
/// and the sentence that hold the byte at `at` are.
export fn xenoglyphSegmentsBackward(text: [*]const u8, len: usize, at: usize) usize {
    const bytes = text[0..len];
    var n: usize = 0;
    inline for (.{ xenoglyph.word, xenoglyph.sentence }) |segments| {
        var it: segments.Iterator = .initAt(bytes, .fromRaw(len));
        while (it.prevSpan()) |_| n += 1;
        if (segments.spanAt(bytes, .fromRaw(at))) |span| n += span.len().raw();
        n += segments.boundaryBefore(bytes, .fromRaw(at)).raw();
    }
    return n;
}

export fn xenoglyphWidth(text: [*]const u8, len: usize) usize {
    const both = xenoglyph.width.string(text[0..len], .{}).add(xenoglyph.width.string(text[0..len], .{ .method = .codepoint, .ambiguous = .wide })) catch return 0;
    return both.raw();
}

export fn xenoglyphBackward(text: [*]const u8, len: usize) usize {
    if (len == 0) return 0;
    var it: xenoglyph.grapheme.Iterator(.terminal) = .initAt(text[0..len], .fromRaw(len));
    var n: usize = 0;
    while (it.prevSpan()) |_| n += 1;
    const before = xenoglyph.grapheme.boundaryBefore(text[0..len], .fromRaw(len), .{});
    if (!xenoglyph.grapheme.boundaryAfter(text[0..len], before, .{}).eql(.fromRaw(len))) return 0;
    return n;
}

export fn xenoglyphStream(cp: u32) bool {
    var b: xenoglyph.grapheme.Breaker(.{}) = .{};
    return b.next(@truncate(cp));
}

export fn xenoglyphProperties(cp: u32) u32 {
    const c: u21 = @truncate(cp);
    return @as(u32, @backingInt(xenoglyph.generalCategory(c))) +
        @backingInt(xenoglyph.eastAsianWidth(c)) +
        @backingInt(xenoglyph.graphemeBreak(c)) +
        @backingInt(xenoglyph.indicConjunctBreak(c)) +
        @backingInt(xenoglyph.wordBreak(c)) +
        @backingInt(xenoglyph.sentenceBreak(c)) +
        @backingInt(xenoglyph.lineBreak(c)) +
        @backingInt(xenoglyph.script(c)) +
        @backingInt(xenoglyph.bidiClass(c)) +
        @backingInt(xenoglyph.joiningType(c)) +
        @as(u8, @bitCast(xenoglyph.emoji(c))) +
        @as(u32, @bitCast(xenoglyph.core(c))) +
        @as(u32, @intCast(xenoglyph.scriptExtensions(c).len));
}

/// How many ranges the property or value `name` names has.
export fn xenoglyphRanges(name: [*]const u8, len: usize) usize {
    const properties = xenoglyph.properties;
    const given = name[0..len];
    var n: usize = properties.whiteSpaceRanges().len + properties.coreRanges(.alphabetic).len;
    if (properties.propertyNamed(given, .exact)) |property| switch (property) {
        .binary => |b| n += properties.binaryRanges(b).len,
        else => n += 1,
    };
    if (properties.binaryNamed(given, .loose)) |b| n += properties.binaryRanges(b).len;
    if (properties.scriptNamed(given, .loose)) |s| n += properties.scriptRanges(s).len + properties.scriptExtensionRanges(s).len + s.code().len;
    if (properties.generalCategoryNamed(given, .loose)) |value| switch (value) {
        .category => |gc| n += properties.generalCategoryRanges(gc).len,
        .group => |g| n += properties.generalCategoryGroupRanges(g).len,
    };
    if (properties.graphemeBreakNamed(given, .loose)) |v| n += properties.graphemeBreakRanges(v).len;
    if (properties.wordBreakNamed(given, .loose)) |v| n += properties.wordBreakRanges(v).len;
    if (properties.sentenceBreakNamed(given, .loose)) |v| n += properties.sentenceBreakRanges(v).len;
    return n;
}

export fn xenoglyphColumns(cp: u32) usize {
    return xenoglyph.width.codepoint(@truncate(cp), .{}).raw();
}

export fn xenoglyphClusterColumns(cluster: [*]const u8, len: usize) usize {
    return xenoglyph.width.cluster(cluster[0..len], .{}).raw();
}

/// The text in a field, and how much of each end of it would fit.
export fn xenoglyphField(text: [*]const u8, len: usize, columns: usize, out: [*]u8, out_len: usize) isize {
    const bytes = text[0..len];
    const start = xenoglyph.width.prefix(bytes, .fromRaw(columns), .{}).span;
    const end = xenoglyph.width.suffix(bytes, .fromRaw(columns), .{ .method = .codepoint }).span;
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    _ = xenoglyph.width.fit(&w, bytes, .fromRaw(columns), .{ .mark = "\u{2026}", .pad = .around }, .{}) catch return -1;
    return @intCast(w.buffered().len + start.len().raw() + end.len().raw());
}

export fn xenoglyphUtf8(text: [*]const u8, len: usize, out: [*]u8, out_len: usize) isize {
    const bytes = text[0..len];
    if (xenoglyph.utf8.printableAscii(bytes) or xenoglyph.utf8.wellFormed(bytes) == len) return @intCast(len);
    if (xenoglyph.utf8.decode(bytes).code_point == xenoglyph.utf8.replacement) return -1;
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    var it: xenoglyph.utf8.Iterator = .init(bytes);
    xenoglyph.utf8.encode(&w, &it) catch return -2;
    return @intCast(w.buffered().len);
}

export fn xenoglyphLines(text: [*]const u8, len: usize) usize {
    var it = xenoglyph.lines(text[0..len]);
    var n: usize = 0;
    while (it.nextBreak()) |b| n += @intFromBool(b.mandatory);
    return n;
}

/// How many lines there are by each of CSS's choices.
export fn xenoglyphStyledLines(text: [*]const u8, len: usize) usize {
    var n: usize = 0;
    inline for ([_]xenoglyph.line.Options{
        .{ .strictness = .normal, .chinese_or_japanese = true },
        .{ .strictness = .loose, .chinese_or_japanese = true },
        .{ .words = .break_all },
        .{ .words = .keep_all },
    }) |options| {
        var it: xenoglyph.line.Iterator(options) = .init(text[0..len]);
        while (it.nextSpan()) |_| n += 1;
    }
    return n;
}

export fn xenoglyphNormalize(text: [*]const u8, len: usize, out: [*]u8, out_len: usize) isize {
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    xenoglyph.normalize.write(&w, .nfc, text[0..len]) catch return -1;
    xenoglyph.normalize.write(&w, .nfkd, text[0..len]) catch return -1;
    xenoglyph.normalize.write(&w, .nfkc_casefold, text[0..len]) catch return -1;
    xenoglyph.normalize.write(&w, .nfkc_simple_casefold, text[0..len]) catch return -1;
    if (xenoglyph.normalize.quickCheck(.nfkc, text[0..len]) == .no) return -3;
    if (!xenoglyph.normalize.equal(.nfkd, text[0..len], w.buffered())) return -4;
    if (!xenoglyph.normalize.isNormalized(.nfd, text[0..len])) return -2;
    return @intCast(w.buffered().len);
}

export fn xenoglyphUnaccented(text: [*]const u8, len: usize, out: [*]u8, out_len: usize) isize {
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    xenoglyph.normalize.stripAccents(&w, text[0..len]) catch return -1;
    var it: xenoglyph.normalize.Unaccented = .init(text[0..len]);
    var n: usize = 0;
    while (it.next()) |_| n += 1;
    return @intCast(w.buffered().len + n);
}

export fn xenoglyphCodePoint(cp: u32, next: u32) usize {
    const c: u21 = @truncate(cp);
    var buffer: [18]u21 = undefined;
    const case = xenoglyph.case;
    return @as(usize, xenoglyph.normalize.combiningClass(c)) +
        xenoglyph.normalize.decompose(c, .nfkc, &buffer).len +
        (xenoglyph.normalize.compose(c, @truncate(next)) orelse 0) +
        case.simpleLower(c) + case.simpleUpper(c) + case.simpleTitle(c) + case.simpleFold(c) +
        case.simpleFoldOrbit(c).len + (case.nextFolding(c) orelse 0) + @intFromBool(case.softDotted(c));
}

export fn xenoglyphCase(text: [*]const u8, len: usize, out: [*]u8, out_len: usize) isize {
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    inline for (.{ .lower, .upper, .title, .fold }) |mapping| {
        xenoglyph.case.write(&w, mapping, text[0..len], .{ .language = .turkic }) catch return -1;
        xenoglyph.case.write(&w, mapping, text[0..len], .{ .language = .dutch }) catch return -1;
        xenoglyph.case.write(&w, mapping, text[0..len], .{ .language = .armenian }) catch return -1;
    }
    if (xenoglyph.case.equal(.default, text[0..len], "x", .{})) return -2;
    if (xenoglyph.case.equal(.canonical, text[0..len], "x", .{})) return -3;
    if (xenoglyph.case.equal(.identifier, text[0..len], "x", .{})) return -4;
    return @intCast(w.buffered().len);
}

export fn xenoglyphBidi(text: [*]const u8, len: usize, levels: [*]xenoglyph.bidi.Level, scratch: [*]xenoglyph.bidi.Scratch, runs: [*]xenoglyph.bidi.Run) usize {
    const bytes = text[0..len];
    const p: xenoglyph.bidi.Paragraph = .resolve(bytes, .fromRaw(0), .{}, .{ .levels = levels[0..len], .scratch = scratch[0..len] });
    const l = p.line(p.span, runs[0..len]);
    var it = l.visual();
    var n: usize = @intFromBool(len > 0 and p.levelAt(.fromRaw(0)) == 1);
    var level_runs = p.runs();
    while (level_runs.next()) |_| n += 1;
    while (it.next()) |_| n += 1;
    return n + @intFromBool(xenoglyph.bidi.mirror('(') != null) + @intFromBool(xenoglyph.bidi.pairedBracket('[') != null);
}

export fn xenoglyphBidiClasses(classes: [*]const u8, len: usize, levels: [*]xenoglyph.bidi.Level, scratch: [*]xenoglyph.bidi.Scratch, runs: [*]xenoglyph.bidi.Run) usize {
    const bidi = xenoglyph.bidi;
    // The classes as an enum's numbers, one for each class of the text.
    var list: [64]bidi.BidiClass = undefined;
    const given = list[0..@min(len, list.len)];
    for (given, classes[0..given.len]) |*class, number| class.* = std.enums.fromInt(bidi.BidiClass, number) orelse return 0;
    const level = bidi.resolveClasses(given, .{}, .{ .levels = levels[0..given.len], .scratch = scratch[0..given.len] });
    return bidi.reorderClasses(given, levels[0..given.len], 0, given.len, level, runs[0..given.len]).len;
}

export fn xenoglyphIdna(name: [*]const u8, len: usize, out: [*]u8, out_len: usize) isize {
    const idna = xenoglyph.idna;
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    const ascii = idna.toAscii(&w, name[0..len], .url) catch return -1;
    const shown = idna.toUnicode(&w, name[0..len], .{}) catch return -2;
    const valid = idna.check2008(name[0..len]) catch return -3;
    if (ascii.any() or shown.any() or valid.any()) return -4;
    if (len > 0 and idna.status2008(name[0]) == .disallowed) return -5;
    return @intCast(w.buffered().len);
}

export fn xenoglyphPunycode(text: [*]const u8, len: usize, out: [*]u8, out_len: usize) isize {
    var code_points: [64]u21 = undefined;
    const decoded = xenoglyph.punycode.decode(text[0..len], &code_points) catch return -1;
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    xenoglyph.punycode.encode(&w, decoded) catch return -2;
    return @intCast(w.buffered().len);
}

export fn xenoglyphEncoding(label: [*]const u8, label_len: usize, bytes: [*]const u8, len: usize, out: [*]u8, out_len: usize) isize {
    const e = xenoglyph.encoding.forLabel(label[0..label_len]) orelse return -1;
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    // Every decoder and encoder, by the encoding the label names.
    const used = xenoglyph.encoding.decode(&w, e, bytes[0..len], .{}) catch return -2;
    const text = w.buffered();
    var back: std.Io.Writer = .fixed(out[text.len..out_len]);
    xenoglyph.encoding.encode(&back, xenoglyph.encoding.outputEncoding(used), text, .{}) catch return -3;
    return @intCast(text.len + back.buffered().len);
}

export fn xenoglyphEncodingStream(encoding: u32, bytes: [*]const u8, len: usize, last: bool, out: [*]u8, out_len: usize) isize {
    const encodings = xenoglyph.encoding.labels();
    const e = encodings[encoding % encodings.len].encoding;
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    var decoder: xenoglyph.encoding.Decoder = .init(e, .{ .mode = .fatal });
    decoder.decode(&w, bytes[0..len], last) catch return -1;
    const text = w.buffered();
    var back: std.Io.Writer = .fixed(out[text.len..out_len]);
    var encoder: xenoglyph.encoding.Encoder = .init(e, .{ .mode = .fatal });
    encoder.encode(&back, text, last) catch return -2;
    if (!xenoglyph.encoding.asciiCompatible(e)) return -3;
    return @intCast(xenoglyph.encoding.name(e).len + back.buffered().len);
}

/// The most likely encoding's place in the list, and what the guess rests on.
export fn xenoglyphGuess(bytes: [*]const u8, len: usize) u32 {
    const guess = xenoglyph.guess.encoding(bytes[0..len], .{});
    return @as(u32, @backingInt(guess.encoding)) * 1000 + @as(u32, @backingInt(guess.basis)) * 101 + guess.rating;
}

export fn xenoglyphCollation(a: [*]const u8, a_len: usize, b: [*]const u8, b_len: usize, out: [*]u8, out_len: usize) isize {
    const order = xenoglyph.collation.compare(a[0..a_len], b[0..b_len], .{ .numeric = true, .alternate = .shifted, .strength = .identical });
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    xenoglyph.collation.sortKey(&w, a[0..a_len], .{ .case_level = true, .case_first = .upper }) catch return -1;
    return @as(isize, @backingInt(order)) * 1000 + @as(isize, @intCast(w.buffered().len));
}

/// Sorting by a language's rules, and finding by its letters.
export fn xenoglyphTailored(rules: [*]const u8, rules_len: usize, text: [*]const u8, len: usize, needle: [*]const u8, needle_len: usize, out: [*]u8, out_len: usize) isize {
    const collation = xenoglyph.collation;
    var room: xenoglyph.tailoring.Room(32) = .{};
    const language = xenoglyph.tailoring.parse(rules[0..rules_len], &.{}, room.buffers(), null) catch return -1;
    var options = language.options();
    options.backwards = true;
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    collation.sortKey(&w, text[0..len], options) catch return -2;
    var n = w.buffered().len;
    var found = collation.matches(text[0..len], needle[0..needle_len], options);
    while (found.next()) |span| n += span.len().raw();
    if (collation.find(text[0..len], needle[0..needle_len], .{ .strength = .primary }) != null) n += 1;
    var elements: collation.Elements = .init(text[0..len], options);
    while (elements.next()) |e| n += @intFromBool(e.cased() == .upper);
    if (len > 0 and collation.rootElement(text[0]) == null) n += 1;
    return @intCast(n);
}

export fn xenoglyphSecurity(a: [*]const u8, a_len: usize, b: [*]const u8, b_len: usize) isize {
    const security = xenoglyph.security;
    // Logical skeletons need no buffers; the checks and level read the first text.
    const class = security.confusable(a[0..a_len], b[0..b_len], .{ .direction = .logical }, .{ .{}, .{} });
    const failed = security.check(a[0..a_len], .highly_restrictive);
    const level = security.restrictionLevel(b[0..b_len]);
    const confusable: isize = if (class) |c| @as(isize, @backingInt(c)) + 1 else 0;
    return confusable * 1000 + @as(isize, @as(u8, @bitCast(failed))) * 10 + @as(isize, @backingInt(level));
}

/// A code point's name found again, and its numeric value, block, age and orientation.
export fn xenoglyphCharacter(cp: u32, out: *xenoglyph.names.Buffer) isize {
    const c: u21 = @truncate(cp);
    var n: isize = @backingInt(xenoglyph.block(c));
    n += @backingInt(xenoglyph.age(c));
    n += @backingInt(xenoglyph.verticalOrientation(c));
    n += @backingInt(xenoglyph.numericType(c));
    if (xenoglyph.numericValue(c)) |v| n += v.denominator;
    if (xenoglyph.properties.blockRange(xenoglyph.block(c))) |range| n += range[1] - range[0];
    n += @intCast(xenoglyph.properties.ageRanges(xenoglyph.age(c)).len);
    n += @intCast(xenoglyph.names.aliases(c).len);
    const name = xenoglyph.names.of(c, out) orelse return -1;
    return if (xenoglyph.names.find(name, .loose) == c) n else -2;
}

export fn xenoglyphSkeleton(text: [*]const u8, len: usize, levels: [*]xenoglyph.bidi.Level, scratch: [*]xenoglyph.bidi.Scratch, runs: [*]xenoglyph.bidi.Run, out: [*]u8, out_len: usize) isize {
    const security = xenoglyph.security;
    const bytes = text[0..len];
    var w: std.Io.Writer = .fixed(out[0..out_len]);
    // As the text is shown, which is where the caller's buffers are used.
    security.skeleton(&w, bytes, .{ .direction = .first_strong }, .{ .levels = levels[0..len], .scratch = scratch[0..len], .runs = runs[0..len] }) catch return -1;
    if (security.resolvedScripts(bytes).isEmpty()) return -2;
    if (len > 0 and security.identifierStatus(text[0]) == .restricted) return -3;
    if (len > 0 and security.identifierType(text[0]).obsolete) return -4;
    return @intCast(w.buffered().len);
}
