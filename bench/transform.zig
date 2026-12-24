//! Normalization and case mapping throughput: `bay bench`, or
//! `zig-out/bench/transform [--smoke] [--row PREFIX]` by hand. A unit is one
//! pass over a 64 KiB text, written to a writer that discards it, so MB/s is
//! 65.5 / (ms a unit). CI compiles this and times nothing.
const std = @import("std");
const xenoglyph = @import("xenoglyph");
const shakedown = @import("shakedown");
const provenance = @import("preflight_bench_options");
const corpus = @import("corpus.zig");

const WorkloadError = std.Io.Writer.Error;

const Context = struct {
    texts: [@typeInfo(corpus.Kind).@"enum".field_names.len][]const u8,
    /// The accented Latin text decomposed, so that NFC has work to do.
    decomposed: []const u8 = "",
    /// The mixed text and the same with its last letter in the other case:
    /// a caseless match reads both to their end.
    cased: [2][]const u8 = .{ "", "" },
    sink: std.Io.Writer.Discarding,

    fn text(c: *const Context, kind: corpus.Kind) []const u8 {
        return c.texts[@backingInt(kind)];
    }

    fn normal(comptime form: xenoglyph.normalize.Form, comptime kind: ?corpus.Kind) fn (*Context, u64) WorkloadError!void {
        return struct {
            fn run(c: *Context, units: u64) WorkloadError!void {
                const input = if (kind) |k| c.text(k) else c.decomposed;
                for (0..@intCast(units)) |_| try xenoglyph.normalize.write(&c.sink.writer, form, input);
            }
        }.run;
    }

    fn mapped(comptime mapping: xenoglyph.case.Mapping, comptime kind: corpus.Kind) fn (*Context, u64) WorkloadError!void {
        return struct {
            fn run(c: *Context, units: u64) WorkloadError!void {
                for (0..@intCast(units)) |_| try xenoglyph.case.write(&c.sink.writer, mapping, c.text(kind), .{});
            }
        }.run;
    }

    fn caseless(comptime match: xenoglyph.case.Match) fn (*Context, u64) WorkloadError!void {
        return struct {
            fn run(c: *Context, units: u64) WorkloadError!void {
                for (0..@intCast(units)) |_| std.mem.doNotOptimizeAway(xenoglyph.case.equal(match, c.cased[0], c.cased[1], .{}));
            }
        }.run;
    }
};

const Row = shakedown.bench.Row(Context, WorkloadError);

const rows = [_]Row{
    .{ .name = "nfc of mixed", .unit = "64KiB", .run = Context.normal(.nfc, .mixed) },
    .{ .name = "nfc of decomposed latin", .unit = "64KiB", .run = Context.normal(.nfc, null) },
    .{ .name = "nfd of latin", .unit = "64KiB", .run = Context.normal(.nfd, .latin) },
    .{ .name = "nfkc of mixed", .unit = "64KiB", .run = Context.normal(.nfkc, .mixed) },
    .{ .name = "nfd of cjk", .unit = "64KiB", .run = Context.normal(.nfd, .cjk) },
    .{ .name = "nfkc_casefold of mixed", .unit = "64KiB", .run = Context.normal(.nfkc_casefold, .mixed) },
    .{ .name = "nfkc_casefold of latin", .unit = "64KiB", .run = Context.normal(.nfkc_casefold, .latin) },
    .{ .name = "nfkc_simple_casefold of mixed", .unit = "64KiB", .run = Context.normal(.nfkc_simple_casefold, .mixed) },
    .{ .name = "nfkc_simple_casefold of latin", .unit = "64KiB", .run = Context.normal(.nfkc_simple_casefold, .latin) },
    .{ .name = "lower ascii", .unit = "64KiB", .run = Context.mapped(.lower, .ascii) },
    .{ .name = "upper latin", .unit = "64KiB", .run = Context.mapped(.upper, .latin) },
    .{ .name = "fold mixed", .unit = "64KiB", .run = Context.mapped(.fold, .mixed) },
    .{ .name = "title mixed", .unit = "64KiB", .run = Context.mapped(.title, .mixed) },
    .{ .name = "default caseless match of mixed", .unit = "64KiB", .run = Context.caseless(.default) },
    .{ .name = "canonical caseless match of mixed", .unit = "64KiB", .run = Context.caseless(.canonical) },
    .{ .name = "identifier caseless match of mixed", .unit = "64KiB", .run = Context.caseless(.identifier) },
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var discard: [256]u8 = undefined;
    var c: Context = .{ .texts = undefined, .sink = .init(&discard) };
    for (&c.texts, 0..) |*t, i| t.* = try corpus.build(arena, @fromBackingInt(@intCast(i)));
    var decomposed: std.Io.Writer.Allocating = .init(arena);
    try xenoglyph.normalize.write(&decomposed.writer, .nfd, c.text(.latin));
    c.decomposed = decomposed.written();
    for (&c.cased, [_][]const u8{ "e", "E" }) |*text, last| text.* = try std.mem.concat(arena, u8, &.{ c.text(.mixed), last });
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try shakedown.bench.run(WorkloadError, init.gpa, init.io, &writer.interface, &c, &rows, .{ .commit = provenance.commit, .cpu = provenance.cpu, .os = provenance.os }, try .fromArguments(args[1..]));
    try writer.interface.flush();
}
