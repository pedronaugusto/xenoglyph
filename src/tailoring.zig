//! A language's order, read from the rules CLDR publishes it as (UTS #35,
//! part 5, "Collation Rule Syntax"): `&N<ñ<<<Ñ` puts ñ after n as a letter of
//! its own, and Ñ after it by case. `parse` reads the rules into the caller's
//! buffers, as a `collation.Tailoring` that `collation.Options` takes. The
//! rules of the languages are data, which this package does not hold.
//!
//! What is read:
//!
//! - `& x`, a reset: what follows is placed after `x`, a character or a
//!   sequence, as the root and the rules so far order it. `&[before 1] x`,
//!   `2` or `3` place it before `x`. `&[last regular]` is after every letter
//!   and before Han, `&[last tertiary ignorable]` what has no weight, and
//!   `&[last secondary ignorable]` and `&[last primary ignorable]` what has
//!   one of case or of accents alone; `first` is the other end of each.
//! - `< y`, `<< y`, `<<< y`, `= y`: `y` comes after the one before it by a
//!   letter, by an accent, by case or a variant, or is the same. `<<<< y`
//!   is a level below, which `.quaternary` strength reads.
//!   `<* abc-f` places each of a list, with ranges.
//! - `y / z`: `y` sorts as its place and then `z`. `p | y`: `y` has the place
//!   where it follows `p`, which weighs as it does elsewhere.
//! - `[import de-u-co-phonebk]`: the rules the caller gives under that name
//!   stand here.
//! - `[reorder Grek Cyrl]`: the scripts named, by ISO 15924 code, before the
//!   others; `others` or `Zzzz` is where the others go. Han goes with
//!   `Hani`. Spaces, punctuation, symbols, currency signs and digits stay
//!   before them all, but for those named: `space`, `punct`, `symbol`,
//!   `currency`, `digit`.
//! - `[strength 1]` to `4` or `I`, `[alternate shifted]`, `[backwards 2]`,
//!   `[caseFirst upper]`, `[caseLevel on]` and `[numericOrdering on]`, which
//!   `Tailoring.options` gives; `[normalization on]`, which is always so, and
//!   `[optimize [a-z]]`, a hint that changes no order.
//! - `[suppressContractions [Ии]]`: what the root has begin with one of these
//!   characters, or ranges of them, weighs as its characters do apart. White
//!   space between them is nothing, and `\` stands before one as in a sequence.
//! - `#` and what follows it on a line is a comment. White space ends a
//!   sequence. `'` around characters, or `\` before one, takes them as they
//!   are; ASCII but for letters and digits is written so. `\u` and four
//!   hexadecimal digits, or `\U` and eight, are a code point; one of that
//!   ASCII, or of white space, stands in `'` as the character itself would.
//!   In `'` a backslash is written `\\`.
//!
//! Every rule text CLDR publishes is of these. What its syntax has besides is
//! `error.Unsupported`: `[maxVariable]`, `[hiraganaQ]`, the other positions,
//! `\n` and its like, a set in `[suppressContractions]` that is more than
//! characters and ranges, or that names the first of a sequence the rules
//! placed before it, and the scripts whose weights are implicit (Tangut and
//! its like). Nothing here allocates.
const std = @import("std");
const aegis = @import("aegis");
const collation = @import("collation.zig");
const normalize = @import("normalize.zig");
const properties = @import("properties.zig");
const utf8 = @import("utf8.zig");
const domains = @import("domains.zig");

const Element = collation.Element;
const Tailoring = collation.Tailoring;
const Entry = Tailoring.Entry;
const Script = properties.Script;

pub const ParseError = error{
    /// Not a rule: a stray character, a missing sequence, an open quote or
    /// bracket, a range that does not ascend, a character of a starred list
    /// that has a decomposition or a combining class, a script reordered
    /// twice, ill-formed UTF-8, or U+FFFD to U+FFFF, which keep their weights.
    InvalidRule,
    /// A rule of CLDR's syntax that is not read here.
    Unsupported,
    /// `[import]` of a name the caller gave no rules for, or through more than
    /// `max_imports` texts, one in another.
    MissingImport,
    /// A relation its reset does not allow: before any reset, after what has
    /// no weight at that level, stronger than `[before n]`, or with no room
    /// before the reset (the digit zero, or what the numbers of `numeric`
    /// take their place after).
    InvalidReset,
    /// A sequence of more than `Tailoring.max_sequence` code points in NFD,
    /// or of more than `collation.max_elements` elements, or more than
    /// `Tailoring.max_scripts` scripts to reorder, or more than
    /// `Tailoring.max_suppressed` characters and ranges to suppress.
    TooLong,
    /// The buffers are too small.
    OutOfRoom,
};

/// The memory a tailoring is made in. Each sequence placed takes one of
/// `entries`, one of `nodes` and at most one of `families` (but `=` only the
/// first), and as many of `code_points` and `elements` as it has: in the
/// languages CLDR has, seldom more than three of each. One that several rules
/// place takes them for each, and one with a prefix takes its elements twice
/// and the prefix's. The tailoring keeps `entries`, `code_points` and
/// `elements`; the others are free after `parse`. At most 65535 nodes are used.
pub const Buffers = struct {
    entries: []Entry,
    code_points: []u21,
    elements: []Element,
    nodes: []Node,
    families: []Family,
};

/// Buffers for `sequences` of them, with four code points and elements each,
/// as one value to declare. It must not move while the tailoring is in use.
pub fn Room(comptime sequences: usize) type {
    return struct {
        const Self = @This();

        entries: [sequences]Entry = undefined,
        code_points: [sequences * 4]u21 = undefined,
        elements: [sequences * 4]Element = undefined,
        nodes: [sequences]Node = undefined,
        families: [sequences]Family = undefined,

        pub fn buffers(room: *Self) Buffers {
            return .{ .entries = &room.entries, .code_points = &room.code_points, .elements = &room.elements, .nodes = &room.nodes, .families = &room.families };
        }
    };
}

/// A weight a rule makes, in the list of those made after one weight of the
/// root table. While rules are read, the low half of a weight is the link of
/// its node; when all are read it becomes the node's place in its list.
pub const Node = struct {
    /// The nodes beside it, each as a link: its index and one, or 0 for none.
    before: u16,
    next: u16,
    place: u16,
};

/// The levels a relation is at.
pub const Level = enum(u2) { primary, secondary, tertiary, quaternary };

/// The list of the weights made after one of the root's: at a level, after
/// the root weight `root`, among elements with the same weights at the levels
/// before. `parse` finds one by a hash of those, whose buckets are in the same
/// buffer.
pub const Family = struct {
    level: Level,
    primary: u32 = 0,
    secondary: u32 = 0,
    tertiary: u32 = 0,
    root: u16 = 0,
    /// The first and the last node of the list, as links.
    first: u16 = 0,
    last: u16 = 0,
    /// The family after it in its bucket: its index and one, or 0 for none.
    after: u32 = 0,
    /// The first family of the bucket that has this one's index, whatever its
    /// own is, or 0.
    bucket: u32 = 0,

    /// Whether it is of the accents before the root's.
    fn accents(f: Family) bool {
        return f.level == .secondary and f.primary == 0 and f.root == Element.common_secondary >> 16;
    }

    fn alike(a: Family, b: Family) bool {
        return a.level == b.level and a.primary == b.primary and a.secondary == b.secondary and a.tertiary == b.tertiary and a.root == b.root;
    }

    fn hash(f: Family) u64 {
        const words = [_]u32{ @backingInt(f.level), f.primary, f.secondary, f.tertiary, f.root };
        return std.hash.Wyhash.hash(0, std.mem.asBytes(&words));
    }
};

/// The primary weight after the last script's and before Han's, in whose
/// block `[reorder]` counts it: `[last regular]`.
const last_regular = collation.han_core_base - 1;

/// The weights of what has only one of case, which the root has none of: above
/// every tertiary weight there, so that it sorts after what has more.
const case_alone = 0x1f << 16;
/// The least and the greatest weight of an accent alone in the root.
const first_accent = 0x21 << 16;
const last_accent = 0x127 << 16;
/// The place of the first accent put before all of the root's. Those have no
/// room below them but above a letter's own weight, whose places are for what
/// rules put after a letter by an accent, and sort before these.
const accent_places = 0x8000;

/// A rule text that `[import]` of `name` stands for: `hr`, `und-u-co-search`,
/// as the rules that import it write it.
pub const Import = struct { name: []const u8, rules: []const u8 };

/// How many texts `[import]` goes through, one in another.
pub const max_imports = 8;

/// The tailoring `rules` describe, made in `buffers`. `imports` are the texts
/// it or they may import, in any order. On an error `failed`, where given, is
/// the offset in `rules` it was found at; in a text imported, that of its
/// `[import]`.
///
/// The rules are read twice, first for the sequences alone, so that each is
/// found by halving while the weights are made: the time is that of the text,
/// the buffers, and sorting the sequences once.
pub fn parse(rules: []const u8, imports: []const Import, buffers: Buffers, failed: ?*domains.Bytes) ParseError!Tailoring {
    var names: Builder = .{ .rules = rules, .imports = imports, .buffers = buffers, .reading = .sequences };
    const noted = names.read();
    names.arrange();
    for (buffers.families) |*f| f.bucket = 0;
    var b: Builder = .{ .rules = rules, .imports = imports, .buffers = buffers, .reading = .weights, .result = names.result };
    errdefer if (failed) |at| {
        at.* = .fromRaw(b.at);
    };
    try b.read();
    // An error of the first reading has come again in the second, or one before it has.
    noted catch |err| {
        b.at = names.at;
        return err;
    };
    try b.join();
    b.finish();
    return b.result;
}

/// A sequence as written, in UTF-8; what does not fit has too many code
/// points.
const Text = aegis.bounded.Array(u8, 4 * Tailoring.max_sequence);
const Weighed = aegis.bounded.Array(Element, collation.max_elements);

const Builder = struct {
    rules: []const u8,
    at: usize = 0,
    imports: []const Import,
    /// How many imports what is read now is in.
    depth: usize = 0,
    buffers: Buffers,
    /// What is taken from the rules: the sequences they place, or, when those
    /// are in order, all the rest.
    reading: enum { sequences, weights },
    /// How much of each buffer is in use.
    entries: usize = 0,
    code_points: usize = 0,
    elements: usize = 0,
    nodes: usize = 0,
    families: usize = 0,
    /// The tailoring so far: every sequence the rules place, those not come to
    /// yet with no elements.
    result: Tailoring = .{},
    /// Where the scripts' blocks are, once a `[reorder]` has asked.
    blocks: ?Blocks = null,
    /// What `[reorder]` asks for. The result has it only when all rules are
    /// read, since they place sequences in the root's order.
    moves: @FieldType(Tailoring, "moves") = .init,
    /// What `[suppressContractions]` names so far.
    suppressed: @FieldType(Tailoring, "suppressed") = .init,
    /// Whether a sequence placed has a prefix.
    prefixed: bool = false,
    /// Whether there has been a reset, which relations follow.
    placed: bool = false,
    /// The elements of the sequence placed last, or of the reset.
    current: Weighed = .init,
    /// Under `[before n]`, the level it names.
    before: ?Level = null,
    /// No relation has followed the reset yet.
    first: bool = false,

    fn read(b: *Builder) ParseError!void {
        while (b.skipBlank()) switch (b.rules[b.at]) {
            '&' => try b.reset(),
            '<', '=' => try b.relation(),
            '[' => try b.setting(),
            else => return error.InvalidRule,
        };
    }

    /// Goes to the next character of a rule; false at the end.
    fn skipBlank(b: *Builder) bool {
        var comment = false;
        while (b.at < b.rules.len) {
            const d = utf8.decode(b.rules[b.at..]);
            if (comment) {
                if (endsLine(d.code_point)) comment = false;
            } else if (d.code_point == '#') {
                comment = true;
            } else if (!blank(d.code_point)) return true;
            b.at += d.len;
        }
        return false;
    }

    fn peek(b: *const Builder) ?u8 {
        return if (b.at < b.rules.len) b.rules[b.at] else null;
    }

    /// The code point at `at`, whatever it is.
    fn take(b: *Builder) ParseError!u21 {
        if (b.at == b.rules.len) return error.InvalidRule;
        const d = utf8.decode(b.rules[b.at..]);
        if (reserved(d.code_point)) return error.InvalidRule;
        b.at += d.len;
        return d.code_point;
    }

    /// The next code point of a sequence, quotes and escapes resolved, or
    /// null where it ends.
    fn literal(b: *Builder, quoted: *bool) ParseError!?u21 {
        while (b.peek()) |lead| {
            if (lead == '\'') {
                b.at += 1;
                // Two are one of them, inside a quotation and outside.
                if (b.peek() == '\'') return try b.take();
                quoted.* = !quoted.*;
                continue;
            }
            if (lead == '\\') return try b.escape(quoted.*);
            if (!quoted.* and (syntax(lead) or blank(utf8.decode(b.rules[b.at..]).code_point))) return null;
            return try b.take();
        }
        if (quoted.*) return error.InvalidRule;
        return null;
    }

    /// The code point the backslash at `at` begins. CLDR's text is unescaped
    /// before it is read as rules (UTS #35 part 5, "Collation Rule Syntax"), so
    /// a code point given by number has to be quoted where itself would. A
    /// backslash and another character are that one, as ICU's parser has it;
    /// between quotation marks, where that parser and the unescaping differ,
    /// only two of them are read.
    fn escape(b: *Builder, quoted: bool) ParseError!u21 {
        const start = b.at;
        errdefer b.at = start;
        b.at += 1;
        const kind = b.peek() orelse return error.InvalidRule;
        switch (kind) {
            'u', 'U' => {
                b.at += 1;
                const cp = try b.hexadecimal(if (kind == 'u') 4 else 8);
                if (!quoted and (blank(cp) or (cp < 0x80 and syntax(@intCast(cp))))) return error.InvalidRule;
                return cp;
            },
            '0'...'9', 'a'...'t', 'v'...'z', 'A'...'T', 'V'...'Z' => return error.Unsupported,
            else => {
                if (quoted and kind != '\\') return error.InvalidRule;
                return b.take();
            },
        }
    }

    fn hexadecimal(b: *Builder, digits: usize) ParseError!u21 {
        if (b.rules.len - b.at < digits) return error.InvalidRule;
        var value: u32 = 0;
        for (b.rules[b.at..][0..digits]) |c| {
            const digit = std.fmt.charToDigit(c, 16) catch return error.InvalidRule;
            value = (value << 4) | digit;
        }
        const cp = aegis.int.narrow(u21, value) orelse return error.InvalidRule;
        if (!std.unicode.utf8ValidCodepoint(cp) or reserved(cp)) return error.InvalidRule;
        b.at += digits;
        return cp;
    }

    /// The sequence at `at`, after any white space.
    fn text(b: *Builder) ParseError!Text {
        _ = b.skipBlank();
        var out: Text = .init;
        var quoted = false;
        while (try b.literal(&quoted)) |cp| try append(&out, cp);
        if (out.len() == 0) return error.InvalidRule;
        return out;
    }

    /// What is between the brackets at `at`, which it goes past.
    fn bracket(b: *Builder) ParseError![]const u8 {
        const end = std.mem.findScalarPos(u8, b.rules, b.at, ']') orelse return error.InvalidRule;
        defer b.at = end + 1;
        return b.rules[b.at + 1 .. end];
    }

    fn reset(b: *Builder) ParseError!void {
        b.at += 1;
        b.placed = true;
        b.before = null;
        b.first = true;
        b.current = .init;
        while (b.skipBlank() and b.rules[b.at] == '[') {
            const start = b.at;
            errdefer b.at = start;
            var words = std.mem.tokenizeAny(u8, try b.bracket(), " \t\r\n");
            const word = words.next() orelse return error.InvalidRule;
            if (std.mem.eql(u8, word, "before") and b.before == null) {
                const level = words.next() orelse return error.InvalidRule;
                b.before = if (std.mem.eql(u8, level, "1")) .primary else if (std.mem.eql(u8, level, "2")) .secondary else if (std.mem.eql(u8, level, "3")) .tertiary else return error.InvalidRule;
                if (words.next() != null) return error.InvalidRule;
                continue;
            }
            const last = std.mem.eql(u8, word, "last");
            if (!last and !std.mem.eql(u8, word, "first")) return error.Unsupported;
            const where = words.rest();
            // No elements, as those of a character with no weight.
            if (std.mem.eql(u8, where, "tertiary ignorable")) return;
            const element: Element = if (last and std.mem.eql(u8, where, "regular"))
                .{ .primary = last_regular << 16, .secondary = Element.common_secondary, .tertiary = Element.common_tertiary, .variable = false }
            else if (std.mem.eql(u8, where, "secondary ignorable"))
                .{ .primary = 0, .secondary = 0, .tertiary = case_alone, .variable = false }
            else if (std.mem.eql(u8, where, "primary ignorable"))
                .{ .primary = 0, .secondary = if (last) last_accent else first_accent, .tertiary = Element.common_tertiary, .variable = false }
            else
                return error.Unsupported;
            return b.current.append(element) catch aegis.assert.never("the elements were just cleared");
        }
        const anchor = try b.text();
        try b.weigh(anchor.constItems(), &b.current);
    }

    /// Adds the elements of `sequence`, as the rules so far have it, to `out`.
    fn weigh(b: *Builder, sequence: []const u8, out: *Weighed) ParseError!void {
        if (b.reading == .sequences) return;
        var it: collation.Elements = .init(sequence, .{ .tailoring = &b.result });
        while (it.next()) |e| {
            if (strengthOf(e) == null) continue;
            out.append(e) catch return error.TooLong;
        }
    }

    fn relation(b: *Builder) ParseError!void {
        const start = b.at;
        var level: ?Level = null;
        if (b.rules[b.at] == '=') b.at += 1 else {
            while (b.peek() == '<') b.at += 1;
            level = switch (b.at - start) {
                1 => .primary,
                2 => .secondary,
                3 => .tertiary,
                4 => .quaternary,
                else => {
                    b.at = start;
                    return error.InvalidRule;
                },
            };
        }
        {
            errdefer b.at = start;
            try b.allow(level);
        }
        if (b.peek() == '*') {
            b.at += 1;
            return b.list(level);
        }
        var sequence = try b.text();
        var prefix: usize = 0;
        if (b.skipBlank() and b.rules[b.at] == '|') {
            b.at += 1;
            prefix = sequence.len();
            const after = try b.text();
            sequence.appendSlice(after.constItems()) catch return error.TooLong;
        }
        var extension: ?Text = null;
        if (b.skipBlank() and b.rules[b.at] == '/') {
            b.at += 1;
            extension = try b.text();
        }
        errdefer b.at = start;
        try b.place(level, sequence.constItems(), .{ .prefix = prefix, .extension = if (extension) |*x| x.constItems() else null });
    }

    /// Whether `[before n]` allows a relation at `level`: the first is at the
    /// level it names, and none after it is stronger.
    fn allow(b: *const Builder, level: ?Level) ParseError!void {
        const named = b.before orelse return;
        if (b.reading == .sequences) return;
        if (b.first and level != named) return error.InvalidReset;
        if (level) |l| if (@backingInt(l) < @backingInt(named)) return error.InvalidReset;
    }

    /// Places each character of a starred list. Each must be one that no
    /// normalization changes or moves (UTS #35 part 5, "Orderings"), so that
    /// the list is the same characters in every form.
    fn list(b: *Builder, level: ?Level) ParseError!void {
        _ = b.skipBlank();
        var quoted = false;
        var last: ?u21 = null;
        var empty = true;
        while (true) {
            if (try b.literal(&quoted)) |cp| {
                try b.placeOne(level, cp);
                last = cp;
                empty = false;
                continue;
            }
            if (b.peek() != '-') break;
            b.at += 1;
            const from = last orelse return error.InvalidRule;
            const to = try b.literal(&quoted) orelse return error.InvalidRule;
            if (to <= from) return error.InvalidRule;
            for (@as(usize, from) + 1..@as(usize, to) + 1) |cp| {
                if (cp >= 0xd800 and cp <= 0xdfff) continue;
                try b.placeOne(level, @intCast(cp));
            }
            last = null;
        }
        if (empty) return error.InvalidRule;
    }

    fn placeOne(b: *Builder, level: ?Level, cp: u21) ParseError!void {
        if (reserved(cp)) return error.InvalidRule;
        var one: Text = .init;
        try append(&one, cp);
        var it: normalize.Iterator(.nfd) = .init(one.constItems());
        if (it.next() != cp or it.next() != null or normalize.combiningClass(cp) != 0) return error.InvalidRule;
        try b.place(level, one.constItems(), .{});
    }

    /// What a relation has beside its sequence: how many of its first bytes are
    /// a prefix, and what it is extended by.
    const Beside = struct { prefix: usize = 0, extension: ?[]const u8 = null };

    /// Gives `sequence` the place after the current one by `level`, or its own
    /// where that is null, and makes it the current one.
    fn place(b: *Builder, level: ?Level, sequence: []const u8, beside: Beside) ParseError!void {
        if (b.reading == .sequences) return b.note(sequence);
        if (!b.placed) return error.InvalidReset;
        if (level) |l| try b.advance(l);
        // Only the first after `[before n]` goes before; the others follow it.
        b.first = false;
        const start = b.elements;
        try b.keep(b.current.constItems());
        setCase(b.buffers.elements[start..b.elements], sequence[beside.prefix..]);
        // The sequences after this one follow its place, not its extension.
        if (beside.extension) |x| {
            var more: Weighed = .init;
            try b.weigh(x, &more);
            if (b.current.len() + more.len() > collation.max_elements) return error.TooLong;
            try b.keep(more.constItems());
        }
        try b.enter(sequence, beside.prefix, start);
    }

    fn keep(b: *Builder, elements: []const Element) ParseError!void {
        if (b.buffers.elements.len - b.elements < elements.len) return error.OutOfRoom;
        @memcpy(b.buffers.elements[b.elements..][0..elements.len], elements);
        b.elements += elements.len;
    }

    /// Enters `sequence` with no elements yet.
    fn note(b: *Builder, sequence: []const u8) ParseError!void {
        const key = try nfd(sequence);
        const code_points = key.constItems();
        if (b.buffers.code_points.len - b.code_points < code_points.len or b.entries == b.buffers.entries.len) return error.OutOfRoom;
        b.buffers.entries[b.entries] = .{
            .key = aegis.int.narrow(u32, b.code_points) orelse return error.OutOfRoom,
            .key_len = aegis.int.narrow(u8, code_points.len) orelse aegis.assert.never("a sequence is at most max_sequence"),
        };
        b.entries += 1;
        @memcpy(b.buffers.code_points[b.code_points..][0..code_points.len], code_points);
        b.code_points += code_points.len;
        for (code_points) |cp| if (cp < 0x80) b.result.ascii.set(cp);
    }

    /// Puts the sequences entered in order, each once.
    fn arrange(b: *Builder) void {
        const code_points = b.buffers.code_points[0..b.code_points];
        const entries = b.buffers.entries[0..b.entries];
        std.mem.sortUnstable(Entry, entries, code_points, earlier);
        var kept: usize = 0;
        for (entries) |entry| {
            if (kept > 0 and std.mem.eql(u21, keyOf(code_points, entry), keyOf(code_points, entries[kept - 1]))) continue;
            entries[kept] = entry;
            kept += 1;
        }
        b.result.entries = entries[0..kept];
        b.result.code_points = code_points;
        b.result.elements = b.buffers.elements;
    }

    /// Gives `sequence` the elements kept from `start` on, instead of those an
    /// earlier rule gave it.
    fn enter(b: *Builder, sequence: []const u8, prefix: usize, start: usize) ParseError!void {
        const key = try nfd(sequence);
        const code_points = b.result.code_points;
        const at = std.sort.binarySearch(Entry, b.result.entries, Sought{ .code_points = code_points, .key = key.constItems() }, Sought.against) orelse
            // The first reading had no room for it.
            return error.OutOfRoom;
        const entry = &b.buffers.entries[at];
        entry.elements = aegis.int.narrow(u32, start) orelse return error.OutOfRoom;
        if (entry.elements == Entry.unplaced) return error.OutOfRoom;
        entry.elements_len = aegis.int.narrow(u8, b.elements - start) orelse aegis.assert.never("a sequence has at most max_elements");
        const before = try nfd(sequence[0..prefix]);
        entry.prefix_len = aegis.int.narrow(u8, before.len()) orelse aegis.assert.never("a sequence is at most max_sequence");
        if (prefix != 0) b.prefixed = true;
    }

    /// Puts the elements of its prefix before those of each sequence that has
    /// one, now that all rules have said what a prefix weighs; a shorter
    /// sequence first, which may be the prefix of another.
    fn join(b: *Builder) ParseError!void {
        if (!b.prefixed) return;
        for (2..Tailoring.max_sequence + 1) |len| for (b.buffers.entries[0..b.result.entries.len]) |*entry| {
            if (entry.key_len != len or entry.prefix_len == 0) continue;
            var before: Text = .init;
            for (keyOf(b.result.code_points, entry.*)[0..entry.prefix_len]) |cp| try append(&before, cp);
            var all: Weighed = .init;
            try b.weigh(before.constItems(), &all);
            all.appendSlice(b.buffers.elements[entry.elements..][0..entry.elements_len]) catch return error.TooLong;
            const start = b.elements;
            try b.keep(all.constItems());
            entry.elements = aegis.int.narrow(u32, start) orelse return error.OutOfRoom;
            if (entry.elements == Entry.unplaced) return error.OutOfRoom;
            entry.elements_len = aegis.int.narrow(u8, all.len()) orelse aegis.assert.never("a sequence has at most max_elements");
        };
    }

    /// Makes the current elements those of the place after them by `level`,
    /// or, first after `[before n]`, of the place before.
    fn advance(b: *Builder, level: Level) ParseError!void {
        // What only a weaker level reads is dropped: `&ä < x` follows a.
        while (b.current.len() > 0) {
            const last = strengthOf(b.current.constItems()[b.current.len() - 1]) orelse aegis.assert.never("elements that weigh nothing are left out");
            if (@backingInt(last) <= @backingInt(level)) break;
            _ = b.current.pop();
        }
        // After what has no weight there is room for an accent, and for a case.
        if (b.current.len() == 0) {
            if (b.before != null) return error.InvalidReset;
            const made: Element = switch (level) {
                .primary, .quaternary => return error.InvalidReset,
                .secondary => .{ .primary = 0, .secondary = try b.insert(.{ .level = .secondary }, Element.common_secondary), .tertiary = Element.common_tertiary, .variable = false },
                .tertiary => .{ .primary = 0, .secondary = 0, .tertiary = try b.insert(.{ .level = .tertiary }, case_alone), .variable = false },
            };
            return b.current.append(made) catch aegis.assert.never("the elements are none");
        }
        const items = b.current.items();
        var last = items.len - 1;
        // Of an implicit weight's two elements the first has the accent and case.
        if (level != .primary and items[last].continues() and last > 0) last -= 1;
        const x = &items[last];
        switch (level) {
            .primary => {
                x.primary = try b.insert(.{ .level = .primary }, x.primary);
                // The accent and case are those of a new letter.
                const accented = if (x.continues() and last > 0) &items[last - 1] else x;
                accented.secondary = Element.common_secondary;
                accented.tertiary = Element.common_tertiary;
                accented.case = .of_weight;
            },
            .secondary => {
                x.secondary = try b.insert(.{ .level = .secondary, .primary = x.primary }, x.secondary);
                x.tertiary = Element.common_tertiary;
            },
            .tertiary => x.tertiary = try b.insert(.{ .level = .tertiary, .primary = x.primary, .secondary = x.secondary }, x.tertiary),
            .quaternary => {
                const among: Family = .{ .level = .quaternary, .primary = x.primary, .secondary = x.secondary, .tertiary = x.tertiary };
                x.quaternary = @truncate(try b.insert(among, x.quaternary));
                b.result.quaternary = true;
            },
        }
        if (level != .quaternary) x.quaternary = 0;
        x.case = .of_weight;
    }

    /// A new weight right after `weight`, or right before it for the first
    /// relation after `[before n]`. `among` says at what level and among which
    /// elements; the root's weight is filled in here.
    fn insert(b: *Builder, among: Family, weight: u32) ParseError!u32 {
        const nodes = b.buffers.nodes;
        // A link is 16 bits.
        if (b.nodes == nodes.len or b.nodes == std.math.maxInt(u16)) return error.OutOfRoom;
        var key = among;
        key.root = @intCast(weight >> 16);
        // The link the new one goes behind, 0 the root's weight itself.
        var behind: u16 = @truncate(weight);
        const goes_before = b.first and b.before != null;
        // Before a root weight is after all that follows the one below it,
        // which need not be any character's.
        const below = goes_before and behind == 0;
        if (below) {
            if (key.root == 0) return error.InvalidReset;
            key.root -= 1;
        }
        if ((key.root == 0 and key.level != .quaternary) or (key.level == .primary and key.root == collation.number_primary >> 16)) return error.InvalidReset;
        if (key.accents() and b.nodes >= accent_places) return error.OutOfRoom;
        const family = try b.familyOf(key);
        if (below) {
            behind = family.last;
        } else if (goes_before) {
            behind = nodes[behind - 1].before;
        }
        const link: u16 = @intCast(b.nodes + 1);
        const next = if (behind == 0) family.first else nodes[behind - 1].next;
        nodes[b.nodes] = .{ .before = behind, .next = next, .place = 0 };
        b.nodes += 1;
        if (behind == 0) family.first = link else nodes[behind - 1].next = link;
        if (next == 0) family.last = link else nodes[next - 1].before = link;
        return (@as(u32, key.root) << 16) | link;
    }

    /// The family like `key`, made where there is none.
    fn familyOf(b: *Builder, key: Family) ParseError!*Family {
        const families = b.buffers.families;
        if (families.len == 0) return error.OutOfRoom;
        const bucket = &families[@intCast(key.hash() % families.len)].bucket;
        var at = bucket.*;
        while (at != 0) : (at = families[at - 1].after) {
            if (families[at - 1].alike(key)) return &families[at - 1];
        }
        if (b.families == families.len) return error.OutOfRoom;
        const f = &families[b.families];
        var made = key;
        made.bucket = f.bucket;
        made.after = bucket.*;
        f.* = made;
        // There are at most as many as nodes, whose links are 16 bits.
        b.families += 1;
        bucket.* = @intCast(b.families);
        return f;
    }

    /// Turns every link into the place it stands for.
    fn finish(b: *Builder) void {
        b.result.elements = b.buffers.elements[0..b.elements];
        b.result.moves = b.moves;
        const nodes = b.buffers.nodes;
        for (b.buffers.families[0..b.families]) |f| {
            var position: u16 = if (f.accents()) accent_places - 1 else 0;
            var at = f.first;
            while (at != 0) {
                position += 1;
                nodes[at - 1].place = position;
                at = nodes[at - 1].next;
            }
        }
        for (b.buffers.elements[0..b.elements]) |*e| for ([_]*u32{ &e.primary, &e.secondary, &e.tertiary }) |weight| {
            const link: u16 = @truncate(weight.*);
            if (link != 0) weight.* = (weight.* & 0xffff0000) | nodes[link - 1].place;
        };
        for (b.buffers.elements[0..b.elements]) |*e| if (e.quaternary != 0) {
            e.quaternary = nodes[e.quaternary - 1].place;
        };
    }

    fn setting(b: *Builder) ParseError!void {
        const start = b.at;
        errdefer b.at = start;
        const asked = &b.result.asked;
        var words = std.mem.tokenizeAny(u8, try b.bracket(), " \t\r\n");
        const name = words.next() orelse return error.InvalidRule;
        if (std.mem.eql(u8, name, "suppressContractions")) {
            b.at = start + 1 + words.index;
            return b.suppress();
        }
        if (std.mem.eql(u8, name, "import")) {
            const wanted = words.next() orelse return error.InvalidRule;
            if (words.next() != null) return error.InvalidRule;
            return b.import(wanted);
        }
        if (std.mem.eql(u8, name, "optimize")) {
            // Which characters are common, a hint that changes no order. They
            // stand in brackets of their own, which the first bracket ends.
            const set = words.next() orelse return error.InvalidRule;
            if (set[0] != '[' or !b.skipBlank() or b.rules[b.at] != ']') return error.InvalidRule;
            b.at += 1;
            return;
        }
        if (b.reading == .sequences) return;
        if (std.mem.eql(u8, name, "reorder")) return b.reorder(&words);
        const value = words.next() orelse return error.Unsupported;
        if (words.next() != null) return error.Unsupported;
        if (std.mem.eql(u8, name, "strength")) {
            asked.strength = try oneOf(collation.Strength, value, &.{ "1", "2", "3", "4", "I" }, &.{ .primary, .secondary, .tertiary, .quaternary, .identical });
        } else if (std.mem.eql(u8, name, "alternate")) {
            asked.alternate = try oneOf(@TypeOf(asked.alternate), value, &.{ "non-ignorable", "shifted" }, &.{ .non_ignorable, .shifted });
        } else if (std.mem.eql(u8, name, "caseFirst")) {
            asked.case_first = try oneOf(@TypeOf(asked.case_first), value, &.{ "off", "upper", "lower" }, &.{ .off, .upper, .lower });
        } else if (std.mem.eql(u8, name, "caseLevel")) {
            asked.case_level = try onOff(value);
        } else if (std.mem.eql(u8, name, "numericOrdering")) {
            asked.numeric = try onOff(value);
        } else if (std.mem.eql(u8, name, "normalization")) {
            _ = try onOff(value);
        } else if (std.mem.eql(u8, name, "backwards")) {
            if (!std.mem.eql(u8, value, "2")) return error.InvalidRule;
            asked.backwards = true;
        } else return error.Unsupported;
    }

    /// `[import]`: reads the text of that name where it stands.
    fn import(b: *Builder, name: []const u8) ParseError!void {
        const text_of = for (b.imports) |i| {
            if (std.mem.eql(u8, i.name, name)) break i.rules;
        } else return error.MissingImport;
        if (b.depth == max_imports) return error.MissingImport;
        const rules = b.rules;
        const at = b.at;
        defer {
            b.rules = rules;
            b.at = at;
            b.depth -= 1;
        }
        b.depth += 1;
        b.rules = text_of;
        b.at = 0;
        try b.read();
    }

    /// `[suppressContractions]`, from after its name: a set of characters in
    /// brackets of its own, then the bracket that ends the rule.
    fn suppress(b: *Builder) ParseError!void {
        b.passSpace();
        if (b.peek() != '[') return error.InvalidRule;
        b.at += 1;
        const already = b.result.suppressed.len();
        var last: ?u21 = null;
        while (true) {
            b.passSpace();
            const lead = b.peek() orelse return error.InvalidRule;
            if (lead == ']') break;
            const ranged = lead == '-';
            if (ranged) {
                b.at += 1;
                b.passSpace();
            }
            const c = b.peek() orelse return error.InvalidRule;
            if (c == '-') return error.InvalidRule;
            // A set in the set, a property, a string.
            if (c != '\\' and syntax(c)) return error.Unsupported;
            const cp = if (c == '\\') try b.escape(false) else try b.take();
            if (ranged) {
                const from = last orelse return error.InvalidRule;
                if (cp <= from) return error.InvalidRule;
                const ranges = b.suppressed.items();
                ranges[ranges.len - 1][1] = cp;
                last = null;
                continue;
            }
            b.suppressed.append(.{ cp, cp }) catch return error.TooLong;
            last = cp;
        }
        b.at += 1;
        b.passSpace();
        if (b.peek() != ']' or b.suppressed.len() == already) return error.InvalidRule;
        b.at += 1;
        if (b.reading == .sequences) return;
        b.result.suppressed = b.suppressed;
        // A sequence placed already keeps its place in what is read.
        for (b.result.entries) |entry| if (entry.key_len > 1 and entry.elements != Entry.unplaced) {
            if (b.result.suppresses(b.result.code_points[entry.key])) return error.Unsupported;
        };
    }

    /// Goes past white space, which a `#` among characters does not end.
    fn passSpace(b: *Builder) void {
        while (b.at < b.rules.len) {
            const d = utf8.decode(b.rules[b.at..]);
            if (!blank(d.code_point)) return;
            b.at += d.len;
        }
    }

    /// `[reorder]`: lays the blocks of primary weights from the first script's
    /// to the last implicit weight again, the scripts named in their order. An
    /// unassigned code point goes with the others (UTS #35 part 5, "Collation
    /// Reordering").
    fn reorder(b: *Builder, words: *std.mem.TokenIterator(u8, .any)) ParseError!void {
        if (b.blocks == null) b.blocks = .init();
        const all = if (b.blocks) |*blocks| blocks else aegis.assert.never("the blocks were just found");
        var seen: std.EnumSet(Script) = .empty;
        var groups: std.EnumSet(Group) = .empty;
        var named: aegis.bounded.Array(Tailoring.Move, Tailoring.max_scripts) = .init;
        // How many of them go before the others.
        var ahead: ?usize = null;
        while (words.next()) |code| {
            const block = if (std.meta.stringToEnum(Group, code)) |group| of: {
                if (groups.contains(group)) return error.InvalidRule;
                groups.insert(group);
                break :of all.blockOfGroup(group);
            } else of: {
                const script: Script = if (std.mem.eql(u8, code, "others")) .unknown else properties.scriptNamed(code, .exact) orelse return error.Unsupported;
                if (script == .unknown) {
                    if (ahead != null) return error.InvalidRule;
                    ahead = named.len();
                    continue;
                }
                if (seen.contains(script)) return error.InvalidRule;
                seen.insert(script);
                break :of all.blockOf(script) orelse return error.Unsupported;
            };
            // Hiragana and Katakana are one block, which either names.
            for (named.constItems()) |n| {
                if (n.first == block.first) break;
            } else named.append(block) catch return error.TooLong;
        }
        const before = ahead orelse named.len();
        b.moves = .init;
        // The groups not named stay before all that is, in the root's order.
        const first = if (groups.count() == 0) all.first else all.blockOfGroup(.space).first;
        var to = first;
        if (groups.count() != 0) for (std.enums.values(Group)) |group| if (!groups.contains(group)) {
            to = b.lay(all.blockOfGroup(group), to);
        };
        for (named.constItems()[0..before]) |n| to = b.lay(n, to);
        // The others are what is left between those named.
        var from = all.first;
        while (from < collation.implicit_end) {
            var next: Tailoring.Move = .{ .first = collation.implicit_end, .end = collation.implicit_end, .to = 0 };
            for (named.constItems()) |n| if (n.first >= from and n.first < next.first) {
                next = n;
            };
            if (next.first > from) to = b.lay(.{ .first = from, .end = next.first, .to = 0 }, to);
            from = next.end;
        }
        for (named.constItems()[before..]) |n| to = b.lay(n, to);
    }

    /// Moves `block` to `to`, and gives where it then ends.
    fn lay(b: *Builder, block: Tailoring.Move, at: u16) u16 {
        // A number's weights are one below the digits', where nothing else may be.
        const to = at + @intFromBool(block.first == collation.zero_primary >> 16);
        b.moves.append(.{ .first = block.first, .end = block.end, .to = to }) catch aegis.assert.never("there is a block for each script named and one between each two");
        return to + (block.end - block.first);
    }
};

/// What the root orders before every letter, in its order, and the character
/// each begins with.
const Group = enum {
    space,
    punct,
    symbol,
    currency,
    digit,

    fn first(group: Group) u16 {
        const cp: u21 = switch (group) {
            .space => '\t',
            .punct => '_',
            .symbol => '`',
            .currency => 0xa4,
            .digit => '0',
        };
        const element = collation.rootElement(cp) orelse aegis.assert.never("each has one element");
        return @intCast(element.primary >> 16);
    }
};

/// Where each script's primary weights begin. The root orders the letters of
/// a script together, so each one's go up to where the next one's begin.
const Blocks = struct {
    begins: [scripts.len]?u16,
    first: u16,

    const scripts = std.enums.values(Script);

    fn init() Blocks {
        var blocks: Blocks = .{ .begins = undefined, .first = collation.implicit_base };
        for (scripts, &blocks.begins) |script, *begin| {
            begin.* = beginOf(script);
            if (begin.*) |at| blocks.first = @min(blocks.first, at);
        }
        return blocks;
    }

    /// The least primary of a script's letters with one element; null for a
    /// script with none, and for what is no script.
    fn beginOf(script: Script) ?u16 {
        switch (script) {
            .common, .inherited, .unknown => return null,
            .han => return last_regular,
            else => {},
        }
        var least: ?u16 = null;
        for (properties.scriptRanges(script)) |range| {
            for (range[0]..@as(usize, range[1]) + 1) |cp| {
                const primary = letterPrimary(@intCast(cp)) orelse continue;
                least = @min(least orelse primary, primary);
            }
        }
        return least;
    }

    fn letterPrimary(cp: u21) ?u16 {
        switch (properties.generalCategory(cp)) {
            .uppercase_letter, .lowercase_letter, .titlecase_letter, .other_letter => {},
            else => return null,
        }
        const element = collation.rootElement(cp) orelse return null;
        return if (element.primary == 0) null else @intCast(element.primary >> 16);
    }

    fn blockOfGroup(blocks: *const Blocks, group: Group) Tailoring.Move {
        const end = if (group == .digit) blocks.first else @as(Group, @fromBackingInt(@backingInt(group) + 1)).first();
        return .{ .first = group.first(), .end = end, .to = 0 };
    }

    fn blockOf(blocks: *const Blocks, script: Script) ?Tailoring.Move {
        const first = for (scripts, blocks.begins) |s, begin| {
            if (s == script) break begin orelse return null;
        } else return null;
        // Han's block ends where the unassigned code points' weights begin,
        // the last other script's where the implicit ones do.
        var end: u16 = if (first < collation.implicit_base) collation.implicit_base else collation.unassigned_base;
        for (blocks.begins) |begin| if (begin) |at| if (at > first) {
            end = @min(end, at);
        };
        return .{ .first = first, .end = end, .to = 0 };
    }
};

/// The strongest level an element has a weight at; null for one that has
/// none.
fn strengthOf(e: Element) ?Level {
    if (e.primary != 0) return .primary;
    if (e.secondary != 0) return .secondary;
    if (e.tertiary != 0) return .tertiary;
    return null;
}

/// Gives the letters of `elements`, a tailored sequence's, the case of the
/// letters the root has in `sequence`, one for one, and the last that of all
/// that are left, mixed where they differ: "Ch" as one letter is mixed.
fn setCase(elements: []Element, sequence: []const u8) void {
    var letters: usize = 0;
    for (elements) |e| letters += @intFromBool(e.primary != 0 and !e.continues());
    if (letters == 0) return;
    var cases: [collation.max_elements]Element.Case = @splat(.lower);
    var found: usize = 0;
    var it: collation.Elements = .init(sequence, .{});
    while (it.next()) |e| {
        if (e.primary == 0 or e.continues()) continue;
        const case = e.cased();
        if (found < letters) cases[found] = case else if (cases[letters - 1] != case) cases[letters - 1] = .mixed;
        found += 1;
    }
    var k: usize = 0;
    for (elements) |*e| if (e.primary != 0 and !e.continues()) {
        e.case = cases[k];
        k += 1;
    };
}

/// A sequence in NFD, as an entry has it.
const Key = aegis.bounded.Array(u21, Tailoring.max_sequence);

fn nfd(sequence: []const u8) ParseError!Key {
    var key: Key = .init;
    var it: normalize.Iterator(.nfd) = .init(sequence);
    while (it.next()) |cp| key.append(cp) catch return error.TooLong;
    return key;
}

fn keyOf(code_points: []const u21, entry: Entry) []const u21 {
    return code_points[entry.key..][0..entry.key_len];
}

fn earlier(code_points: []const u21, a: Entry, b: Entry) bool {
    return std.mem.order(u21, keyOf(code_points, a), keyOf(code_points, b)) == .lt;
}

/// The key `enter` looks for among entries.
const Sought = struct {
    code_points: []const u21,
    key: []const u21,

    fn against(s: Sought, entry: Entry) std.math.Order {
        return std.mem.order(u21, s.key, keyOf(s.code_points, entry));
    }
};

fn append(out: *Text, cp: u21) ParseError!void {
    var buffer: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(cp, &buffer) catch aegis.assert.never("a decoded code point is a scalar value");
    out.appendSlice(buffer[0..len]) catch return error.TooLong;
}

/// Pattern_White_Space (PropList.txt).
fn blank(cp: u21) bool {
    return switch (cp) {
        '\t'...'\r', ' ', 0x85, 0x200e, 0x200f, 0x2028, 0x2029 => true,
        else => false,
    };
}

/// What ends a line, and with it a comment (the Unicode Standard, 5.8,
/// "Newline Guidelines").
fn endsLine(cp: u21) bool {
    return switch (cp) {
        '\n', 0x0c, '\r', 0x85, 0x2028, 0x2029 => true,
        else => false,
    };
}

/// U+FFFD to U+FFFF keep the weights the root gives them, and no rule may name
/// one (UTS #35 part 5, "Special noncharacter weights"). Ill-formed UTF-8
/// reads as the first.
fn reserved(cp: u21) bool {
    return cp >= utf8.replacement and cp <= 0xffff;
}

/// ASCII that a rule gives a meaning or keeps one for: all but letters and
/// digits.
fn syntax(c: u8) bool {
    return c > ' ' and c < 0x7f and !std.ascii.isAlphanumeric(c);
}

fn oneOf(comptime T: type, value: []const u8, names: []const []const u8, values: []const T) ParseError!T {
    for (names, values) |name, v| if (std.mem.eql(u8, name, value)) return v;
    return error.InvalidRule;
}

fn onOff(value: []const u8) ParseError!bool {
    return oneOf(bool, value, &.{ "on", "off" }, &.{ true, false });
}
