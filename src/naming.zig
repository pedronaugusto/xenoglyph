//! What the table of character names and its generator share: how names are compared, and what
//! an alias is. This file imports nothing: the generator reads it too, so the bucket it puts a
//! name in is the one a search looks in.

/// The longest name or alias, in bytes.
pub const max_len = 88;

/// How many buckets the names are divided into by their folded form.
pub const buckets = 4096;

/// What NameAliases.txt says an alias is for.
pub const Kind = enum(u8) {
    /// The name as it should have been: a name in the standard never changes.
    correction,
    /// The ISO 6429 name of a control character, which has no name of its own.
    control,
    /// A widely used other name.
    alternate,
    /// A name that was documented and never in a standard.
    figment,
    /// A short form, such as `NBSP`.
    abbreviation,
};

/// Another name of a code point.
pub const Alias = struct { code_point: u21, name: []const u8, kind: Kind };

const jungseong_oe = "HANGULJUNGSEONGOE";

/// `name` as UAX #44's LM2 compares names: upper case, without white space, underscores and
/// medial hyphens, but for the hyphen of U+1180 HANGUL JUNGSEONG O-E, which alone tells it from
/// U+116C. Null where what is left is longer than any name.
pub fn fold(out: *[max_len]u8, name: []const u8) ?[]const u8 {
    var len: usize = 0;
    // Where the last medial hyphen stood in the folded form.
    var hyphen: ?usize = null;
    for (name, 0..) |c, i| switch (c) {
        ' ', '\t'...'\r', '_' => {},
        else => {
            if (c == '-' and i > 0 and i + 1 < name.len and isWord(name[i - 1]) and isWord(name[i + 1])) {
                hyphen = len;
                continue;
            }
            if (len == out.len) return null;
            out[len] = if (c >= 'a' and c <= 'z') c - ('a' - 'A') else c;
            len += 1;
        },
    };
    if (hyphen == jungseong_oe.len - 1 and len == jungseong_oe.len and same(out[0..len], jungseong_oe)) {
        out[len - 1] = '-';
        out[len] = 'E';
        len += 1;
    }
    return out[0..len];
}

fn isWord(c: u8) bool {
    return switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9' => true,
        else => false,
    };
}

fn same(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x != y) return false;
    return true;
}

/// The bucket of a folded name: the high bits of its FNV-1a hash.
pub fn bucket(folded: []const u8) u12 {
    var hash: u32 = 0x811c9dc5;
    for (folded) |c| hash = (hash ^ c) *% 0x01000193;
    return @intCast(hash >> 20);
}
