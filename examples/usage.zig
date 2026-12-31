const std = @import("std");
const xenoglyph = @import("xenoglyph");

pub fn main() !void {
    // --- README:usage ---
    // A family emoji, a flag, a decomposed é and a Devanagari conjunct:
    // four clusters, whatever their code points.
    const text = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467} \u{1f1e8}\u{1f1ed} e\u{301} \u{915}\u{94d}\u{937}";
    var clusters = xenoglyph.graphemes(text);
    var count: usize = 0;
    while (clusters.next()) |cluster| {
        // Each cluster is a slice of `text`; nothing was allocated.
        if (!std.mem.eql(u8, cluster, " ")) count += 1;
    }
    std.debug.assert(count == 4);
    // Terminal columns: each of the four is 2, 2, 1 and 2, and a space 1.
    std.debug.assert(xenoglyph.width.string(text, .{}).eql(.fromRaw(10)));
    // --- README:usage ---
    try columns();
    cursor();
    words();
    stepping();
    properties();
    stream();
    lines();
    wrapping();
    bidirectional();
    try encodings();
    guessing();
    try collating();
    try tailored();
    finding();
    checking();
    try transform();
}

fn columns() !void {
    // --- README:columns ---
    const width = xenoglyph.width;
    // What fits five columns: a wide character is not cut in half.
    const title = "\u{65e5}\u{672c}\u{8a9e} text";
    const part = width.prefix(title, .fromRaw(5), .{});
    std.debug.assert(std.mem.eql(u8, part.span.of(title), "\u{65e5}\u{672c}"));
    std.debug.assert(part.columns.eql(.fromRaw(4)));
    // A field of eight: cut with a mark, or filled with spaces.
    var out: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out);
    _ = try width.fit(&w, title, .fromRaw(8), .{ .mark = "\u{2026}" }, .{});
    std.debug.assert(std.mem.eql(u8, w.buffered(), "\u{65e5}\u{672c}\u{8a9e} \u{2026}"));
    w = .fixed(&out);
    _ = try width.fit(&w, "12.50", .fromRaw(8), .{ .pad = .before }, .{});
    std.debug.assert(std.mem.eql(u8, w.buffered(), "   12.50"));
    // --- README:columns ---
}

fn cursor() void {
    // --- README:cursor ---
    // A cursor at the end of "e" and a combining acute, a flag and "x".
    const text = "e\u{301}\u{1f1e8}\u{1f1ed}x";
    var at: xenoglyph.Bytes = .fromRaw(text.len);
    // Left a cluster at a time: the text before is read only as far as the
    // rules need, never from the start of the text.
    at = xenoglyph.grapheme.boundaryBefore(text, at, .{});
    std.debug.assert(at.eql(.fromRaw(11)));
    at = xenoglyph.grapheme.boundaryBefore(text, at, .{});
    std.debug.assert(at.eql(.fromRaw(3)));
    // Right again.
    std.debug.assert(xenoglyph.grapheme.boundaryAfter(text, at, .{}).eql(.fromRaw(11)));
    // An iterator steps both ways from any boundary.
    var it: xenoglyph.grapheme.Iterator(.{}) = .initAt(text, .fromRaw(text.len));
    std.debug.assert(std.mem.eql(u8, it.prev().?, "x"));
    std.debug.assert(std.mem.eql(u8, it.prev().?, "\u{1f1e8}\u{1f1ed}"));
    std.debug.assert(std.mem.eql(u8, it.next().?, "\u{1f1e8}\u{1f1ed}"));
    // --- README:cursor ---
}

fn words() void {
    // --- README:words ---
    var it = xenoglyph.words("Can't stop: 3.14 is \u{3c0}!");
    var found: [5][]const u8 = undefined;
    var n: usize = 0;
    while (it.next()) |segment| {
        // Segments include the spaces and punctuation between words.
        if (xenoglyph.word.isWordLike(segment)) {
            found[n] = segment;
            n += 1;
        }
    }
    std.debug.assert(n == 5);
    std.debug.assert(std.mem.eql(u8, found[0], "Can't"));
    std.debug.assert(std.mem.eql(u8, found[2], "3.14"));
    var sentences = xenoglyph.sentences("It works. Mr. Smith agrees? Yes.");
    std.debug.assert(std.mem.eql(u8, sentences.next().?, "It works. "));
    // --- README:words ---
}

fn stepping() void {
    // --- README:stepping ---
    const text = "Open file.txt, please. Thanks!";
    // The word under a pointer, from any byte of it.
    const under = xenoglyph.word.spanAt(text, .fromRaw(8)).?;
    std.debug.assert(std.mem.eql(u8, under.of(text), "file.txt"));
    // The word left of a cursor, over what is no word.
    var it: xenoglyph.word.Iterator = .initAt(text, .fromRaw(15));
    while (it.prev()) |segment| if (xenoglyph.word.isWordLike(segment)) break;
    std.debug.assert(it.offset().eql(.fromRaw(5)));
    // The sentence a byte is in, and where it starts.
    std.debug.assert(xenoglyph.sentence.boundaryBefore(text, .fromRaw(text.len)).eql(.fromRaw(23)));
    // --- README:stepping ---
}

fn properties() void {
    // --- README:properties ---
    std.debug.assert(xenoglyph.generalCategory('A') == .uppercase_letter);
    std.debug.assert(xenoglyph.script(0x3b1) == .greek);
    std.debug.assert(xenoglyph.eastAsianWidth(0x3042) == .wide);
    std.debug.assert(xenoglyph.emoji(0x1f600).presentation);
    std.debug.assert(xenoglyph.core(0x5f).xid_continue);
    std.debug.assert(xenoglyph.lineBreak(' ') == .space);
    // Code points shared by scripts list them all.
    std.debug.assert(xenoglyph.scriptExtensions(0x0964).len > 1);
    std.debug.assert(xenoglyph.numericValue(0xbd).?.float() == 0.5);
    std.debug.assert(xenoglyph.block(0x3b1) == .greek_and_coptic);
    std.debug.assert(xenoglyph.age(0x20ac).isIn(.v2_1));
    // Names go both ways.
    var buffer: xenoglyph.names.Buffer = undefined;
    std.debug.assert(std.mem.eql(u8, xenoglyph.names.of(0x20ac, &buffer).?, "EURO SIGN"));
    std.debug.assert(xenoglyph.names.find("euro sign", .loose) == 0x20ac);
    // --- README:properties ---
}

fn transform() !void {
    // --- README:transform ---
    var out: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out);
    // "e" and a combining acute compose to "é"; "ﬁ" stays, as it is canonical.
    try xenoglyph.normalize.write(&w, .nfc, "cafe\u{301} \u{fb01}");
    std.debug.assert(std.mem.eql(u8, w.buffered(), "caf\u{e9} \u{fb01}"));
    std.debug.assert(xenoglyph.normalize.equal(.nfkc, "\u{fb01}", "fi"));
    w = .fixed(&out);
    try xenoglyph.case.write(&w, .upper, "stra\u{df}e", .{});
    std.debug.assert(std.mem.eql(u8, w.buffered(), "STRASSE"));
    std.debug.assert(xenoglyph.case.equal(.default, "Ma\u{df}e", "MASSE", .{}));
    // Canonical caseless match normalizes too; identifier caseless match
    // uses NFKC_Casefold, which also drops default ignorables (a soft hyphen).
    std.debug.assert(xenoglyph.case.equal(.canonical, "\u{212b}NGSTR\u{f6}M", "a\u{30a}ngstro\u{308}m", .{}));
    std.debug.assert(xenoglyph.case.equal(.identifier, "\u{2167}_val\u{ad}ue", "viii_VALUE", .{}));
    w = .fixed(&out);
    try xenoglyph.normalize.write(&w, .nfkc_casefold, "\u{fb01}LE\u{2460}");
    std.debug.assert(std.mem.eql(u8, w.buffered(), "file1"));
    w = .fixed(&out);
    try xenoglyph.normalize.stripAccents(&w, "Cr\u{e8}me br\u{fb}l\u{e9}e");
    std.debug.assert(std.mem.eql(u8, w.buffered(), "Creme brulee"));
    w = .fixed(&out);
    try xenoglyph.case.write(&w, .lower, "D\u{130}YARBAKIR", .{ .language = .turkic });
    std.debug.assert(std.mem.eql(u8, w.buffered(), "diyarbak\u{131}r"));
    // --- README:transform ---
}

fn lines() void {
    // --- README:lines ---
    // Where a line may break, and where it must.
    const text = "A (quick) test\u{2014}costs $12.50.\nNext";
    var it = xenoglyph.lines(text);
    // A bracket stays with its word, a dash breaks on either side, a price
    // holds together, and the line feed ends a line whatever the width.
    for ([_][]const u8{ "A ", "(quick) ", "test", "\u{2014}", "costs ", "$12.50.\n" }) |want| {
        const b = it.nextBreak().?;
        std.debug.assert(std.mem.eql(u8, b.span.of(text), want));
        std.debug.assert(b.mandatory == (want[want.len - 1] == '\n'));
    }
    // --- README:lines ---
}

fn wrapping() void {
    // --- README:wrapping ---
    // Korean breaks at spaces only, as CSS's `word-break: keep-all` has it.
    const text = "\u{d55c}\u{ad6d}\u{c5b4} \u{bb38}\u{c7a5}";
    var it: xenoglyph.line.Iterator(.{ .words = .keep_all }) = .init(text);
    std.debug.assert(std.mem.eql(u8, it.next().?, "\u{d55c}\u{ad6d}\u{c5b4} "));
    std.debug.assert(std.mem.eql(u8, it.next().?, "\u{bb38}\u{c7a5}"));
    // --- README:wrapping ---
}

fn stream() void {
    // --- README:stream ---
    // Code points arriving one at a time, as a terminal receives them:
    // `next` says whether each starts a cluster.
    var breaker: xenoglyph.grapheme.Breaker(.terminal) = .{};
    std.debug.assert(breaker.next(0x1f44d)); // thumbs up starts one
    std.debug.assert(!breaker.next(0x1f3fd)); // its skin tone joins it
    std.debug.assert(breaker.next('a'));
    std.debug.assert(breaker.next(0x1f3fd)); // a skin tone after a letter stands alone
    // --- README:stream ---
}

fn bidirectional() void {
    // --- README:bidi ---
    // An English sentence holding a Hebrew word: one paragraph, auto-detected
    // left to right. Levels and runs are on the text's own byte offsets.
    const text = "Read \u{5e9}\u{5dc}\u{5d5}\u{5dd} (shalom) twice.";
    var levels: [text.len]xenoglyph.bidi.Level = undefined;
    var scratch: [text.len]xenoglyph.bidi.Scratch = undefined;
    const paragraph: xenoglyph.bidi.Paragraph = .resolve(text, .fromRaw(0), .{}, .{ .levels = &levels, .scratch = &scratch });
    std.debug.assert(paragraph.direction() == .ltr);
    std.debug.assert(paragraph.levelAt(.fromRaw(5)) == 1); // the Hebrew word
    // After choosing line breaks (here the whole paragraph is one line), each
    // line is reordered: its runs in visual order, left to right.
    var runs: [text.len]xenoglyph.bidi.Run = undefined;
    const line = paragraph.line(paragraph.span, &runs);
    std.debug.assert(line.runs.len == 3);
    std.debug.assert(line.runs[1].direction() == .rtl);
    std.debug.assert(std.mem.eql(u8, line.runs[1].span.of(text), "\u{5e9}\u{5dc}\u{5d5}\u{5dd}"));
    // A right-to-left run shows its code points in reverse: the last letter
    // of the word is drawn first. A bracket in one shows its mirror.
    var visual = line.visual();
    for (0..5) |_| _ = visual.next();
    std.debug.assert(visual.next().?.eql(.fromRaw(11)));
    std.debug.assert(xenoglyph.bidi.mirror('(').? == ')');
    // --- README:bidi ---
}

fn encodings() !void {
    // --- README:encoding ---
    // A label, as a Content-Type or a <meta> gives it, names an encoding.
    const sjis = xenoglyph.encoding.forLabel(" Shift_JIS ").?;
    // Shift_JIS bytes for "日本" decoded to UTF-8; a BOM would have chosen
    // UTF-8 or UTF-16 instead, and `decode` returns what it used.
    var text: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    std.debug.assert(try xenoglyph.encoding.decode(&w, sjis, "\x93\xfa\x96\x7b", .{}) == .shift_jis);
    std.debug.assert(std.mem.eql(u8, w.buffered(), "\u{65e5}\u{672c}"));
    // Encoding back: a code point windows-1252 lacks is written as an HTML
    // reference, as a form submission does; `.fatal` stops at it instead.
    var bytes: [64]u8 = undefined;
    var b: std.Io.Writer = .fixed(&bytes);
    try xenoglyph.encoding.encode(&b, .windows_1252, "caf\u{e9} \u{65e5}", .{});
    std.debug.assert(std.mem.eql(u8, b.buffered(), "caf\xe9 &#26085;"));
    // A stream decodes in pieces of any size: a character split between
    // two pieces is held until the second.
    var decoder: xenoglyph.encoding.Decoder = .init(.gb18030, .{});
    w = .fixed(&text);
    try decoder.decode(&w, "\x81\x30", false);
    try decoder.decode(&w, "\x81\x30", true);
    std.debug.assert(std.mem.eql(u8, w.buffered(), "\u{80}"));
    // --- README:encoding ---
}

fn guessing() void {
    // --- README:guessing ---
    // Bytes nothing names the encoding of, and what the guess rests on.
    const guess = xenoglyph.guess.encoding("\xcf\xf0\xe8\xe2\xe5\xf2, \xec\xe8\xf0", .{});
    std.debug.assert(guess.encoding == .windows_1251);
    std.debug.assert(guess.basis == .reading);
    std.debug.assert(xenoglyph.guess.encoding("caf\u{e9}", .{}).basis == .valid_utf_8);
    // --- README:guessing ---
}

fn collating() !void {
    // --- README:collation ---
    // CLDR's root order: accents after base letters, case after accents.
    const order = xenoglyph.collation.compare;
    std.debug.assert(order("cote", "c\u{f4}te", .{}) == .lt);
    std.debug.assert(order("c\u{f4}te", "C\u{f4}te", .{}) == .lt);
    std.debug.assert(order("resume", "R\u{e9}sum\u{e9}", .{ .strength = .primary }) == .eq);
    // Numbers as numbers, and punctuation set aside.
    std.debug.assert(order("file9", "file10", .{ .numeric = true }) == .lt);
    std.debug.assert(order("di Silva", "diSilva", .{ .alternate = .shifted }) == .eq);
    // A sort key: bytes that compare as the texts do, for an index.
    var key: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&key);
    try xenoglyph.collation.sortKey(&w, "c\u{f4}te", .{});
    std.debug.assert(w.buffered().len > 0);
    // --- README:collation ---
}

fn tailored() !void {
    // --- README:tailoring ---
    // Spanish has a letter ñ after n; the rules are CLDR's, or your own.
    var room: xenoglyph.tailoring.Room(8) = .{};
    const spanish = try xenoglyph.tailoring.parse("&N<\u{f1}<<<\u{d1}", &.{}, room.buffers(), null);
    const compare = xenoglyph.collation.compare;
    std.debug.assert(compare("ca\u{f1}a", "canto", .{}) == .lt);
    std.debug.assert(compare("ca\u{f1}a", "canto", spanish.options()) == .gt);
    // --- README:tailoring ---
}

fn finding() void {
    // --- README:finding ---
    // Without case or accents; the match is a span of the text.
    const text = "R\u{e9}sum\u{e9} of M. Stra\u{df}er";
    const loose: xenoglyph.collation.Options = .{ .strength = .primary };
    const found = xenoglyph.collation.find(text, "resume", loose).?;
    std.debug.assert(std.mem.eql(u8, found.of(text), "R\u{e9}sum\u{e9}"));
    std.debug.assert(xenoglyph.collation.find(text, "strasser", loose) != null);
    std.debug.assert(xenoglyph.collation.find(text, "strasser", .{}) == null);
    // --- README:finding ---
}

fn checking() void {
    // --- README:security ---
    const security = xenoglyph.security;
    // "paypal" with two Cyrillic а: the same skeleton, scripts that do not meet.
    std.debug.assert(security.confusable("paypal", "p\u{430}yp\u{430}l", .{}, .{ .{}, .{} }) == .mixed_script);
    std.debug.assert(security.confusable("scope", "slope", .{}, .{ .{}, .{} }) == null);
    // Restriction levels and the spoof checks of an identifier.
    std.debug.assert(security.restrictionLevel("caf\u{e9}") == .single_script);
    std.debug.assert(security.restrictionLevel("\u{3a9}mega") == .minimally_restrictive);
    const failed = security.check("1\u{9ea}", .highly_restrictive);
    std.debug.assert(failed.mixed_numbers);
    std.debug.assert(!failed.restricted);
    // Shown in display order, each text needs buffers of its own, as long as it.
    var levels: [2][16]xenoglyph.bidi.Level = undefined;
    var scratch: [2][16]xenoglyph.bidi.Scratch = undefined;
    var runs: [2][16]xenoglyph.bidi.Run = undefined;
    const a: security.Buffers = .{ .levels = &levels[0], .scratch = &scratch[0], .runs = &runs[0] };
    const b: security.Buffers = .{ .levels = &levels[1], .scratch = &scratch[1], .runs = &runs[1] };
    std.debug.assert(security.confusable("A1<\u{5e9}\u{5c2}", "\u{391}\u{5e9}\u{5ba}>1", .{}, .{ a, b }) != null);
    // --- README:security ---
}
