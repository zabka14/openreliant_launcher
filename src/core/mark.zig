//! The file that says that what a game's folder holds isn't whole. An install puts it in the folder
//! before it writes there, and takes it away once it has succeeded. A deletion puts it there before the
//! first file goes, and deletes it last. The settings say so of an installation too, but the folder can
//! leave the list and come back, or another one can take its place: the file goes where the files go.

const std = @import("std");
const Io = std.Io;

const strings = @import("strings.zig");

pub const name = "launcher-unfinished.txt";

/// Puts the file in `folder`. Returns whether it wasn't there.
pub fn put(io: Io, folder: Io.Dir) !bool {
    const file = folder.createFile(io, name, .{ .exclusive = true }) catch |err| return switch (err) {
        error.PathAlreadyExists => false,
        else => err,
    };
    defer file.close(io);
    // The file says enough by being there.
    file.writeStreamingAll(io, strings.mark) catch |err| if (err == error.Canceled) return error.Canceled;
    return true;
}

pub fn remove(io: Io, folder: Io.Dir) !void {
    folder.deleteFile(io, name) catch |err| if (err != error.FileNotFound) return err;
}

/// Whether the file is in the folder `path`.
pub fn isIn(io: Io, path: []const u8) Io.Cancelable!bool {
    const folder = Io.Dir.cwd().openDir(io, path, .{}) catch |err| return if (err == error.Canceled) error.Canceled else false;
    defer folder.close(io);
    return if (folder.access(io, name, .{ .follow_symlinks = false })) |_| true else |err| switch (err) {
        error.Canceled => error.Canceled,
        else => false,
    };
}

test "a folder says that it isn't whole until the file is removed" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(path);
    try testing.expect(!try isIn(io, path));
    try testing.expect(try put(io, tmp.dir));
    try testing.expect(try isIn(io, path));
    try testing.expect(!try put(io, tmp.dir));
    try remove(io, tmp.dir);
    try testing.expect(!try isIn(io, path));
    try remove(io, tmp.dir);
}
