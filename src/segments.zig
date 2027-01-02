//! The walk over a text's segments, both ways, that words and sentences share: each gives the rule
//! that finds a segment's end and the one that finds its start.
const aegis = @import("aegis");
const Bytes = @import("domains.zig").Bytes;
const Span = @import("grapheme.zig").Span;

/// `Rules.endOf(bytes, start)` is where the segment that starts at `start` ends, and
/// `Rules.startOf(bytes, end)` where the one that ends at the boundary `end` starts.
pub fn Iterator(comptime Rules: type) type {
    return struct {
        bytes: []const u8,
        /// Private: where the next segment starts; `offset` reads it.
        at: usize = 0,

        const Self = @This();

        pub fn init(bytes: []const u8) Self {
            return .{ .bytes = bytes };
        }

        /// An iterator whose next segment starts at `at`, a boundary of `bytes`:
        /// its start, its end, or where an earlier segment started or ended.
        /// `boundaryBefore` finds one from any offset.
        pub fn initAt(bytes: []const u8, at: Bytes) Self {
            aegis.assert.invariant(at.compare(.fromRaw(bytes.len)) != .gt, "the offset is within the text");
            return .{ .bytes = bytes, .at = at.raw() };
        }

        /// Where the next segment starts.
        pub fn offset(it: *const Self) Bytes {
            return .fromRaw(it.at);
        }

        /// The next segment, or null at the end.
        pub fn next(it: *Self) ?[]const u8 {
            const s = it.nextSpan() orelse return null;
            return s.of(it.bytes);
        }

        /// The next segment's byte range, or null at the end.
        pub fn nextSpan(it: *Self) ?Span {
            if (it.at >= it.bytes.len) return null;
            const start = it.at;
            it.at = Rules.endOf(it.bytes, start);
            return .{ .start = .fromRaw(start), .end = .fromRaw(it.at) };
        }

        /// The segment before `offset()`, or null at the start; `offset()` moves
        /// back to where it starts, so `next` gives it again.
        pub fn prev(it: *Self) ?[]const u8 {
            const s = it.prevSpan() orelse return null;
            return s.of(it.bytes);
        }

        /// The byte range of the segment before `offset()`, or null at the start.
        /// Stepping back over a whole text is linear in it.
        pub fn prevSpan(it: *Self) ?Span {
            const end = it.at;
            if (end == 0) return null;
            it.at = Rules.startOf(it.bytes, end);
            return .{ .start = .fromRaw(it.at), .end = .fromRaw(end) };
        }
    };
}
