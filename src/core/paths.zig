//! Comparing paths.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

/// The order of names by their bytes, for a sort.
pub fn isBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Whether two full paths are written for the same place: whatever their separators, and on Windows
/// in any case. It doesn't read the disk, so a link and what it points at are two places.
pub fn same(gpa: Allocator, a: []const u8, b: []const u8) Allocator.Error!bool {
    const first = try std.fs.path.resolve(gpa, &.{a});
    defer gpa.free(first);
    const second = try std.fs.path.resolve(gpa, &.{b});
    defer gpa.free(second);
    return if (builtin.os.tag == .windows) std.ascii.eqlIgnoreCase(first, second) else std.mem.eql(u8, first, second);
}

/// Whether the full path `path` is written as `folder`, or as a place in it, on the terms of `same`.
pub fn isIn(gpa: Allocator, path: []const u8, folder: []const u8) Allocator.Error!bool {
    var place = path;
    while (true) {
        if (try same(gpa, place, folder)) return true;
        place = std.fs.path.dirname(place) orelse return false;
    }
}

test isIn {
    const gpa = std.testing.allocator;
    const root = if (builtin.os.tag == .windows) "C:\\" else "/";
    try std.testing.expect(try isIn(gpa, root ++ "Games/one", root ++ "Games/one/"));
    try std.testing.expect(try isIn(gpa, root ++ "Games/one/deep/er", root ++ "Games/one"));
    try std.testing.expect(!try isIn(gpa, root ++ "Games/one more", root ++ "Games/one"));
    try std.testing.expect(!try isIn(gpa, root ++ "Games", root ++ "Games/one"));
}

test same {
    const gpa = std.testing.allocator;
    const root = if (builtin.os.tag == .windows) "C:\\" else "/";
    try std.testing.expect(try same(gpa, root ++ "Games/one", root ++ "Games/one/"));
    try std.testing.expect(!try same(gpa, root ++ "Games/one", root ++ "Games/two"));
    try std.testing.expectEqual(builtin.os.tag == .windows, try same(gpa, root ++ "Games/one", root ++ "GAMES/One"));
}
