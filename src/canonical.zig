//! Canonical ordering and canonical composition (UAX #15) over any stream
//! of fully decomposed code points, and the combining classes and primary
//! composites they read, internal to xenoglyph: `normalize` runs it over a
//! text's decomposition, and `case` over the stages of the caseless
//! matches. Nothing allocates.
const std = @import("std");
const aegis = @import("aegis");
const QuickCheck = @import("classes.zig").QuickCheck;
const data = @import("data.zig");

const points = aegis.points;
const tables = data.normalization;

/// What the suite counts of the work here; nothing outside a test build.
const Point = enum { combining_class, pair_search };

/// Canonical_Combining_Class.
pub fn combiningClass(cp: u21) u8 {
    if (!@inComptime()) points.reached(Point.combining_class);
    if (cp > 0x10ffff) return 0;
    return tables.ccc.get(cp);
}

pub const hangul = struct {
    pub const s_base = 0xac00;
    pub const l_base = 0x1100;
    pub const v_base = 0x1161;
    pub const t_base = 0x11a7;
    pub const l_count = 19;
    pub const v_count = 21;
    pub const t_count = 28;
    pub const n_count = v_count * t_count;
    pub const s_count = l_count * n_count;

    pub fn syllable(cp: u21) bool {
        return cp >= s_base and cp < s_base + s_count;
    }
};

/// The primary composite of `first` and `second`, if there is one: the
/// composition canonical composition makes when nothing blocks it.
pub fn compose(first: u21, second: u21) ?u21 {
    // Hangul: L V to LV, LV T to LVT.
    if (first >= hangul.l_base and first < hangul.l_base + hangul.l_count and second >= hangul.v_base and second < hangul.v_base + hangul.v_count)
        return hangul.s_base + ((first - hangul.l_base) * hangul.v_count + second - hangul.v_base) * hangul.t_count;
    if (hangul.syllable(first) and (first - hangul.s_base) % hangul.t_count == 0 and second > hangul.t_base and second < hangul.t_base + hangul.t_count)
        return first + (second - hangul.t_base);
    if (!@inComptime()) points.reached(Point.pair_search);
    const key = (@as(u64, first) << 21) | second;
    const keys = &tables.pair_keys;
    var low: usize = 0;
    var high: usize = keys.len;
    while (low < high) {
        const mid = low + (high - low) / 2;
        if (keys[mid] < key) low = mid + 1 else high = mid;
    }
    if (low < keys.len and keys[low] == key) return tables.pair_composites[low];
    return null;
}

/// Whether `cp` composes with some code point before it: what
/// NFC_Quick_Check=Maybe says, vowel and final jamo included. Few starters
/// do, so one lookup spares nearly every pair of them the search.
fn composesBack(cp: u21) bool {
    const q: QuickCheck = @bitCast(tables.quick_check.get(cp));
    return q.nfc_maybe;
}

/// Canonical ordering, and for `composes` canonical composition, of the
/// fully decomposed code points `Source` gives: anything with `next() ?u21`,
/// `position() Source.Position`, `lastPosition()` (where it stood before the
/// code point `next` gave last) and `seek(Source.Position)`. A run is ordered
/// in a buffer of 32 code points; a longer run is read again from where its
/// non-starters start once for each combining class in it. A position may hold
/// all of its source's state, so one is taken only of a run that has
/// non-starters.
///
/// A source for which reading a run again costs more than passing over its
/// code points has `restrict(class)` too: from there it may leave out the
/// non-starters of every other class, and never a starter.
pub fn Canonical(comptime Source: type, comptime composes: bool) type {
    return struct {
        const Self = @This();
        const capacity = 32;
        const Position = Source.Position;

        /// Private: the decomposed input.
        source: Source,
        /// Private: the run being given out, in canonical order and, for
        /// the composed forms, composed.
        buffer: [capacity]u21 = undefined,
        len: u8 = 0,
        out: u8 = 0,
        /// Private: a starter read past the end of the run; the source
        /// stands after it.
        pending: ?u21 = null,
        /// Private: the non-starters of a run too long for the buffer,
        /// given out a combining class at a time.
        long: ?Long = null,

        /// A run of non-starters too long for the buffer, given out a
        /// combining class at a time.
        pub const Long = struct {
            /// Where the run's non-starters start.
            marks: Position,
            /// The combining classes still to give out after `class`; with
            /// `narrowed`, some of them may be left out of the source since.
            classes: std.bit_set.Static(256),
            narrowed: bool = false,
            /// The combining class being given out, and where its reading
            /// stands: null before the first class and after each.
            class: u8 = 0,
            cursor: ?Position = null,
            /// For the composed forms: the run's starter as the compositions
            /// so far make it, and whether a non-starter of `class` was kept.
            starter: ?u21,
            kept: bool = false,
        };

        /// Over the decomposition of `bytes`, for a `Source` that reads
        /// bytes.
        pub fn init(bytes: []const u8) Self {
            return .{ .source = .{ .bytes = bytes } };
        }

        /// The next code point of the normal form, or null at the end.
        pub fn next(it: *Self) ?u21 {
            while (true) {
                if (it.out < it.len) {
                    defer it.out += 1;
                    return it.buffer[it.out];
                }
                if (it.long != null) {
                    if (it.nextLong()) |cp| return cp;
                    continue;
                }
                if (!it.fill()) return null;
            }
        }

        /// Gathers the next run into the buffer: a starter (or, at the
        /// start of the text, none) and the non-starters after it.
        fn fill(it: *Self) bool {
            it.len = 0;
            it.out = 0;
            if (it.pending) |starter| {
                it.pending = null;
                it.buffer[0] = starter;
                it.len = 1;
                it.gather(starter);
                return true;
            }
            // Only at the start of the text, or after a long run, which ends
            // where a starter is next.
            const first = it.source.next() orelse return false;
            if (combiningClass(first) != 0) {
                // At the start of the text: the run has no starter, and its
                // non-starters begin with this one.
                it.source.seek(it.source.lastPosition());
                it.gather(null);
            } else {
                it.buffer[0] = first;
                it.len = 1;
                it.gather(first);
            }
            return true;
        }

        /// Reads non-starters onto the buffer until a starter, which it
        /// keeps pending or, composed with a lone starter, absorbs. `starter`
        /// is the run's starter; its non-starters begin where the source
        /// stands.
        fn gather(it: *Self, starter: ?u21) void {
            var s = starter;
            // Where the run's non-starters begin, once it has one.
            var marks: Position = undefined;
            while (true) {
                const cp = it.source.next() orelse break;
                if (combiningClass(cp) == 0) {
                    it.finish(s != null);
                    if (composes and it.len == 1 and s != null and composesBack(cp)) {
                        if (compose(it.buffer[0], cp)) |composite| {
                            it.buffer[0] = composite;
                            s = composite;
                            continue;
                        }
                    }
                    it.pending = cp;
                    return;
                }
                if (it.len == @intFromBool(s != null)) marks = it.source.lastPosition();
                if (it.len == capacity) return it.startLong(s, marks);
                it.buffer[it.len] = cp;
                it.len += 1;
            }
            it.finish(s != null);
        }

        /// Puts the buffered run in canonical order and composes it.
        /// `started` when it begins with a starter, or what one composed to,
        /// which is a starter too.
        fn finish(it: *Self, started: bool) void {
            // One code point is in order and composed.
            if (it.len < 2) return;
            const run = it.buffer[0..it.len];
            const marks_from: usize = @intFromBool(started);
            // A stable insertion sort by combining class.
            var i: usize = marks_from + 1;
            while (i < run.len) : (i += 1) {
                const cp = run[i];
                const class = combiningClass(cp);
                var j: usize = i;
                while (j > marks_from and combiningClass(run[j - 1]) > class) : (j -= 1) run[j] = run[j - 1];
                run[j] = cp;
            }
            if (!composes or marks_from == 0) return;
            // Canonical composition: a non-starter composes with the starter
            // unless a kept non-starter of its class stands between.
            var kept: u8 = 1;
            var last: u8 = 0;
            for (run[1..]) |cp| {
                const class = combiningClass(cp);
                if (last != class) if (compose(run[0], cp)) |composite| {
                    run[0] = composite;
                    continue;
                };
                run[kept] = cp;
                kept += 1;
                last = class;
            }
            it.len = kept;
        }

        /// A run longer than the buffer: finds its combining classes and where
        /// its non-starters end, then gives out its starter and the
        /// non-starters a class at a time.
        fn startLong(it: *Self, starter: ?u21, marks: Position) void {
            var scan = it.source;
            scan.seek(marks);
            var end = marks;
            var classes: std.bit_set.Static(256) = .empty;
            while (scan.next()) |cp| {
                const class = combiningClass(cp);
                if (class == 0) break;
                classes.set(class);
                end = scan.position();
            }
            const long: Long = .{ .marks = marks, .classes = classes, .starter = starter };
            it.source.seek(end);
            it.out = 0;
            it.len = 0;
            if (starter) |s| {
                it.buffer[0] = s;
                it.len = 1;
                if (composes) {
                    const result = it.composeLong(&long, s);
                    it.buffer[0] = result.starter;
                    // Every non-starter composed: the starter stays open to
                    // the starter after the run, as in a short run.
                    if (!result.kept) return it.gather(result.starter);
                }
            }
            it.long = long;
        }

        /// The source at the start of a long run's non-starters, to read
        /// those of `class` from.
        fn reading(it: *const Self, long: *const Long, class: u8) Source {
            var scan = it.source;
            scan.seek(long.marks);
            if (@hasDecl(Source, "restrict")) scan.restrict(class);
            return scan;
        }

        /// The next non-starter of `class` in the run `scan` stands in, or
        /// null where the run ends.
        fn nextOf(scan: *Source, class: u8) ?u21 {
            while (scan.next()) |cp| {
                const c = combiningClass(cp);
                if (c == class) return cp;
                if (c == 0) return null;
            }
            return null;
        }

        /// Every composition of a long run, in canonical order: the final
        /// starter, and whether any non-starter is kept.
        fn composeLong(it: *const Self, long: *const Long, first: u21) struct { starter: u21, kept: bool } {
            var starter = first;
            var any_kept = false;
            var classes = long.classes;
            while (classes.toggleFirstSet()) |index| {
                const class: u8 = @intCast(index);
                var scan = it.reading(long, class);
                var kept = false;
                while (nextOf(&scan, class)) |cp| {
                    if (!kept) if (compose(starter, cp)) |composite| {
                        starter = composite;
                        continue;
                    };
                    kept = true;
                    any_kept = true;
                }
            }
            return .{ .starter = starter, .kept = any_kept };
        }

        /// Tells a long run that `source` leaves out some of its non-starters
        /// from here on, so that a class with none left is not read for. Which
        /// are left is looked up only once the class being given out ends: a
        /// reader may need no more than that.
        pub fn narrow(it: *Self) void {
            if (it.long) |*long| long.narrowed = true;
        }

        /// The combining classes of the non-starters `source` gives of a long
        /// run.
        fn classesOf(it: *const Self, long: *const Long) std.bit_set.Static(256) {
            var scan = it.source;
            scan.seek(long.marks);
            var classes: std.bit_set.Static(256) = .empty;
            while (scan.next()) |cp| {
                const class = combiningClass(cp);
                if (class == 0) break;
                classes.set(class);
            }
            return classes;
        }

        /// The next non-starter of a long run, or null when it is done.
        fn nextLong(it: *Self) ?u21 {
            const long = if (it.long) |*run| run else aegis.assert.never("nextLong runs only inside a long run");
            while (true) {
                var scan = it.source;
                if (long.cursor) |cursor| scan.seek(cursor) else {
                    if (long.narrowed) {
                        long.classes.setIntersection(it.classesOf(long));
                        long.narrowed = false;
                    }
                    const class = long.classes.toggleFirstSet() orelse {
                        it.long = null;
                        return null;
                    };
                    long.class = @intCast(class);
                    long.kept = false;
                    scan = it.reading(long, long.class);
                }
                while (nextOf(&scan, long.class)) |cp| {
                    if (composes) if (long.starter) |s| if (!long.kept) if (compose(s, cp)) |composite| {
                        long.starter = composite;
                        continue;
                    };
                    long.kept = true;
                    long.cursor = scan.position();
                    return cp;
                }
                long.cursor = null;
            }
        }
    };
}
