//! How often the code under test comes to one of the points its sources mark
//! (`aegis.points`): what a test counts of a call's work, its table lookups.
//! One count runs at a time, on one thread.
const std = @import("std");
const aegis = @import("aegis");

const points = aegis.points;

/// Counts the points named `point` between `start` and `stop`.
pub const Count = struct {
    /// The point's name, a tag of its file's `Point`.
    point: []const u8,
    count: usize = 0,
    driver: points.Driver = undefined,

    const vtable: points.Driver.VTable = .{ .fault = fault, .shorten = shorten, .yield = yield, .reached = reached };

    /// The count must not move until `stop`.
    pub fn start(c: *Count) error{AlreadyInstalled}!void {
        c.count = 0;
        c.driver = .{ .context = c, .vtable = &vtable };
        try points.install(&c.driver);
    }

    /// Ends the count; how many there were since `start`.
    pub fn stop(c: *Count) usize {
        points.uninstall(&c.driver);
        return c.count;
    }

    fn reached(context: *anyopaque, point: points.Point) void {
        const c: *Count = @ptrCast(@alignCast(context)); // safe: every driver of this vtable is made over a Count by `start`
        if (std.mem.eql(u8, c.point, point.name)) c.count += 1;
    }

    fn fault(_: *anyopaque, _: points.Point) bool {
        return false;
    }

    fn shorten(_: *anyopaque, _: points.Point, n: usize) usize {
        return n;
    }

    fn yield(_: *anyopaque, _: points.Point) void {}
};
