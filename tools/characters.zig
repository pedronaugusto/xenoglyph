//! Numeric type and value, block, age and vertical orientation.
const std = @import("std");
const classes = @import("classes");
const generate = @import("generate.zig");

const Allocator = std.mem.Allocator;

pub fn numericFile(gpa: Allocator, ucd: generate.Ucd, aliases: generate.Aliases) ![]const u8 {
    const types = try generate.filled(gpa, classes.NumericType, .none);
    try generate.enumerated(gpa, ucd, aliases, "extracted/DerivedNumericType.txt", "nt", classes.NumericType, types);
    const values = try generate.filled(gpa, classes.Numeric, .{});
    var lines: generate.Lines = .init(try ucd.read("extracted/DerivedNumericValues.txt"));
    while (try lines.next()) |l| {
        // The fields are a decimal, nothing, and the value as a whole number or a fraction.
        const text = l.field(2);
        const slash = std.mem.findScalar(u8, text, '/') orelse text.len;
        const numerator = try std.fmt.parseInt(i64, text[0..slash], 10);
        const denominator = if (slash == text.len) 1 else try std.fmt.parseInt(u16, text[slash + 1 ..], 10);
        for (l.first..@as(usize, l.last) + 1) |cp| {
            if (types[cp] == .none) return error.ValueWithoutType;
            values[cp] = .{ .type = types[cp], .numerator = numerator, .denominator = denominator };
        }
    }
    for (types, values) |t, v| if (t != v.type) return error.TypeWithoutValue;
    return generate.recordFile(gpa, classes.Numeric, .smallest, "Numeric_Type and Numeric_Value, as `classes.Numeric` records", "extracted/DerivedNumericType.txt, extracted/DerivedNumericValues.txt", values);
}

/// The long names PropertyValueAliases.txt gives the values of `property`, in its order.
pub fn valueNames(gpa: Allocator, ucd: generate.Ucd, property: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, try ucd.read("PropertyValueAliases.txt"), '\n');
    while (lines.next()) |raw| {
        const fields = try generate.aliasFields(gpa, raw) orelse continue;
        if (fields.len >= 3 and std.mem.eql(u8, fields[0], property)) try out.append(gpa, fields[2]);
    }
    return out.toOwnedSlice(gpa);
}

/// `Block`'s values: No_Block, then the blocks of Blocks.txt in order of code point, each by its
/// long name in PropertyValueAliases.txt.
pub const Blocks = struct {
    names: []const []const u8,
    ranges: []const [2]u21,

    pub fn read(gpa: Allocator, ucd: generate.Ucd) !Blocks {
        const long = try valueNames(gpa, ucd, "blk");
        var names: std.ArrayList([]const u8) = .empty;
        var ranges: std.ArrayList([2]u21) = .empty;
        try names.append(gpa, "No_Block");
        var lines: generate.Lines = .init(try ucd.read("Blocks.txt"));
        while (try lines.next()) |l| {
            const want = try generate.loose(gpa, l.field(0));
            try names.append(gpa, for (long) |name| {
                if (std.mem.eql(u8, try generate.loose(gpa, name), want)) break name;
            } else {
                std.log.err("the block {s} is not in PropertyValueAliases.txt", .{l.field(0)});
                return error.UnknownValue;
            });
            try ranges.append(gpa, .{ l.first, l.last });
        }
        if (names.items.len != long.len) return error.BlockWithoutRange;
        return .{ .names = try names.toOwnedSlice(gpa), .ranges = try ranges.toOwnedSlice(gpa) };
    }
};

fn writeFields(gpa: Allocator, w: *std.Io.Writer, names: []const []const u8) !void {
    for (names) |name| try w.print("    {f},\n", .{std.zig.fmtId(try std.ascii.allocLowerString(gpa, name))});
}

pub fn blockFile(gpa: Allocator, ucd: generate.Ucd) ![]const u8 {
    const blocks = try Blocks.read(gpa, ucd);
    const raw = try generate.filled(gpa, u32, 0);
    for (blocks.ranges, 1..) |range, i| @memset(raw[range[0] .. @as(usize, range[1]) + 1], @intCast(i));
    var out: std.Io.Writer.Allocating = .init(gpa);
    const w = &out.writer;
    try generate.header(w, "Block", "Blocks.txt, PropertyValueAliases.txt");
    try w.writeAll("\n/// Block: the long names of PropertyValueAliases.txt, in lower case, `no_block` first and the\n/// rest in order of code point.\npub const Block = enum(u16) {\n");
    try writeFields(gpa, w, blocks.names);
    try w.writeAll("};\n\n/// Each block's first and last code point, `no_block` aside.\npub const ranges = [_][2]u21{\n");
    for (blocks.ranges) |range| try w.print("    .{{ 0x{x}, 0x{x} }},\n", .{ range[0], range[1] });
    try w.writeAll("};\n\n/// Block: an entry is a `Block`.\n");
    try generate.writeShape(w, try generate.shape(gpa, raw, 2, .smallest), "table", "u16");
    return out.toOwnedSlice();
}

/// `Age`'s values: Unassigned, then the versions in order.
pub fn ageNames(gpa: Allocator, ucd: generate.Ucd) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(gpa, "Unassigned");
    for (try valueNames(gpa, ucd, "age")) |name| {
        if (!std.mem.eql(u8, name, "Unassigned")) try out.append(gpa, name);
    }
    return out.toOwnedSlice(gpa);
}

pub fn ageFile(gpa: Allocator, ucd: generate.Ucd) ![]const u8 {
    const names = try ageNames(gpa, ucd);
    const raw = try generate.filled(gpa, u32, 0);
    var lines: generate.Lines = .init(try ucd.read("DerivedAge.txt"));
    while (try lines.next()) |l| {
        const want = try std.mem.replaceOwned(u8, gpa, l.field(0), ".", "_");
        const value = for (names, 0..) |name, i| {
            if (std.mem.eql(u8, name[1..], want)) break i;
        } else return error.UnknownValue;
        @memset(raw[l.first .. @as(usize, l.last) + 1], @intCast(value));
    }
    var out: std.Io.Writer.Allocating = .init(gpa);
    const w = &out.writer;
    try generate.header(w, "Age", "DerivedAge.txt, PropertyValueAliases.txt");
    try w.writeAll(
        \\
        \\/// Age: the version of Unicode that first assigned a code point, `unassigned` first and the
        \\/// versions in order.
        \\pub const Age = enum(u8) {
        \\
    );
    try writeFields(gpa, w, names);
    try w.writeAll(
        \\
        \\    /// The version, as its major and minor number; null for `unassigned`.
        \\    pub fn version(a: Age) ?[2]u8 {
        \\        return if (a == .unassigned) null else versions[@backingInt(a) - 1];
        \\    }
        \\
        \\    /// Whether a code point of this age is assigned in the version `in`.
        \\    pub fn isIn(a: Age, in: Age) bool {
        \\        return a != .unassigned and @backingInt(a) <= @backingInt(in);
        \\    }
        \\};
        \\
        \\const versions = [_][2]u8{
        \\
    );
    var last: [2]u8 = .{ 0, 0 };
    for (names[1..]) |name| {
        const split = std.mem.findScalar(u8, name, '_') orelse return error.UnknownValue;
        const version: [2]u8 = .{ try std.fmt.parseInt(u8, name[1..split], 10), try std.fmt.parseInt(u8, name[split + 1 ..], 10) };
        if (version[0] < last[0] or (version[0] == last[0] and version[1] <= last[1])) return error.UnsortedVersions;
        last = version;
        try w.print("    .{{ {d}, {d} }},\n", .{ version[0], version[1] });
    }
    try w.writeAll("};\n\n/// The code points of each age, as sorted ranges, indexed by `Age`.\npub const ranges = [_][]const [2]u21{\n");
    const in = try gpa.alloc(bool, generate.code_points);
    for (0..names.len) |v| {
        for (raw, in) |a, *x| x.* = a == v;
        try w.writeAll("    ");
        try generate.writeRanges(w, in);
        try w.writeAll(",\n");
    }
    try w.writeAll("};\n\n/// Age: an entry is an `Age`.\n");
    try generate.writeShape(w, try generate.shape(gpa, raw, 1, .smallest), "table", "u8");
    return out.toOwnedSlice();
}

pub fn verticalFile(gpa: Allocator, ucd: generate.Ucd, aliases: generate.Aliases) ![]const u8 {
    const values = try generate.filled(gpa, classes.VerticalOrientation, .rotated);
    try generate.enumerated(gpa, ucd, aliases, "VerticalOrientation.txt", "vo", classes.VerticalOrientation, values);
    return generate.enumFile(gpa, "Vertical_Orientation", "VerticalOrientation.txt", values);
}
