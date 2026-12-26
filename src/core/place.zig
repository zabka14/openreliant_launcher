//! Telling whether two paths lead to the same folder, or one into the other, however they are written.
//! A folder may not be there yet. `paths.zig` compares the paths alone.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const disk = @import("disk.zig");
const paths = @import("paths.zig");
const stand_in = @import("stand_in.zig");

/// A folder, wherever its path leads.
pub const Place = struct {
    /// With no link in it.
    path: []const u8,
    /// Null when it isn't there, or when the system doesn't tell.
    identity: ?disk.Identity,

    pub fn find(arena: Allocator, io: Io, given: []const u8) !Place {
        const path = try follow(arena, io, given);
        return .{ .path = path, .identity = try identify(io, path) };
    }

    /// `given` with its links followed. What isn't there yet is added to what is.
    fn follow(arena: Allocator, io: Io, given: []const u8) ![]const u8 {
        var there = given;
        while (true) {
            const real = Io.Dir.cwd().realPathFileAlloc(io, there, arena) catch |err| switch (err) {
                error.FileNotFound, error.NotDir => {
                    there = std.fs.path.dirname(there) orelse return std.fs.path.resolve(arena, &.{given});
                    continue;
                },
                else => |other| return other,
            };
            const rest = std.mem.trimStart(u8, given[there.len..], if (builtin.os.tag == .windows) "/\\" else "/");
            return std.fs.path.resolve(arena, &.{ real, rest });
        }
    }

    pub fn identify(io: Io, path: []const u8) Io.Cancelable!?disk.Identity {
        const opened = Io.Dir.cwd().openDir(io, path, .{}) catch |err| return if (err == error.Canceled) error.Canceled else null;
        defer opened.close(io);
        return disk.identify(opened) catch null;
    }

    pub fn is(place: Place, arena: Allocator, other: Place) Allocator.Error!bool {
        if (try paths.same(arena, place.path, other.path)) return true;
        return std.meta.eql(place.identity orelse return false, other.identity orelse return false);
    }
};

/// Whether `path` leads to the folder `folder`, or into it.
pub fn isIn(arena: Allocator, io: Io, path: []const u8, folder: []const u8) !bool {
    const whole: Place = try .find(arena, io, folder);
    var at = (try Place.find(arena, io, path)).path;
    while (true) {
        if (try (Place{ .path = at, .identity = try Place.identify(io, at) }).is(arena, whole)) return true;
        at = std.fs.path.dirname(at) orelse return false;
    }
}

test isIn {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    try tmp.dir.createDirPath(io, "one/deep");
    const one = try std.fs.path.join(arena, &.{ root, "one" });
    try stand_in.linkFolder(io, one, try std.fs.path.join(arena, &.{ root, "link" }));
    for ([_][]const u8{ "one", "one/deep/er", "link", "link/new", "link/../one/deep" }) |name|
        try testing.expect(try isIn(arena, io, try std.fs.path.join(arena, &.{ root, name }), one));
    for ([_][]const u8{ "", "one more", "two/one" }) |name|
        try testing.expect(!try isIn(arena, io, try std.fs.path.join(arena, &.{ root, name }), one));
}
