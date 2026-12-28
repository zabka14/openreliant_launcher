//! What the folder of an installation is like: whether the game is in it, and whether the game can
//! write there. The game keeps its settings, its saves and its log in its own folder.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const contract = @import("game.zig");
const Game = contract.Game;
const stand_in = @import("stand_in.zig");

pub const Condition = union(enum) {
    /// The game is in the folder, and can write there.
    writable,
    /// The game is in the folder, and nothing can be written there, for this reason.
    read_only: anyerror,
    /// The game isn't in the folder itself, whatever else the game's description found there.
    absent: contract.Inspection,

    /// A copy whose names are in `arena`.
    pub fn dupe(condition: Condition, arena: Allocator) Allocator.Error!Condition {
        return switch (condition) {
            .writable, .read_only => condition,
            .absent => |found| .{
                .absent = switch (found) {
                    .installed => |folder| .{ .installed = try arena.dupe(u8, folder) },
                    .missing => |file| .{ .missing = try arena.dupe(u8, file) },
                    .no_folder, .unreadable => found,
                    // What the state says of these needs no names.
                    .medium => |medium| .{ .medium = .{ .medium = medium.medium, .edition = .untold } },
                    .nothing => .{ .nothing = .no_engine },
                },
            },
        };
    }
};

/// Looks at the folder `path`, where `game` should be. It leaves nothing in the folder.
pub fn look(arena: Allocator, io: Io, game: *const Game, path: []const u8) contract.InspectError!Condition {
    const found = try game.inspect(arena, io, path, null);
    // The engine is given this folder, and doesn't look inside it.
    if (found != .installed or !std.mem.eql(u8, found.installed, path)) return .{ .absent = found };
    tryWriting(io, path) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => .{ .read_only = err },
    };
    return .writable;
}

/// Makes a file in the folder `path` and removes it. Permissions don't tell enough: the disk may be
/// read-only, and on Windows several lists of rights count.
pub fn tryWriting(io: Io, path: []const u8) !void {
    try io.checkCancel();
    // Cancelled halfway, the file would stay in the player's folder.
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    var folder = try Io.Dir.cwd().openDir(io, path, .{});
    defer folder.close(io);
    // It takes a random name, and gets this one only if it is asked to.
    var file = try folder.createFileAtomic(io, "launcher.tmp", .{});
    file.deinit(io);
}

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    memory: std.heap.ArenaAllocator,

    fn look(fixture: *Fixture, name: []const u8) !Condition {
        const arena = fixture.memory.allocator();
        const root = try fixture.tmp.dir.realPathFileAlloc(testing.io, ".", arena);
        return module.look(arena, testing.io, &stand_in.game, try std.fs.path.join(arena, &.{ root, name }));
    }
};
const module = @This();

test "a folder is tried without leaving anything in it" {
    var fixture: Fixture = .{ .tmp = testing.tmpDir(.{ .iterate = true }), .memory = .init(testing.allocator) };
    defer fixture.memory.deinit();
    defer fixture.tmp.cleanup();
    try testing.expectEqual(contract.Inspection.no_folder, (try fixture.look("gone")).absent);
    try testing.expectEqualStrings("game.dat", (try fixture.look(".")).absent.missing);
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "game.dat", .data = "" });
    try testing.expectEqual(Condition.writable, try fixture.look("."));

    var entries = fixture.tmp.dir.iterate();
    try testing.expectEqualStrings("game.dat", (try entries.next(testing.io)).?.name);
    try testing.expectEqual(null, try entries.next(testing.io));
}

test "a folder that can't be written to says why" {
    var fixture: Fixture = .{ .tmp = testing.tmpDir(.{ .iterate = true }), .memory = .init(testing.allocator) };
    defer fixture.memory.deinit();
    defer fixture.tmp.cleanup();
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "game.dat", .data = "" });
    const path = try fixture.tmp.dir.realPathFileAlloc(testing.io, ".", fixture.memory.allocator());
    defer _ = stand_in.setWritable(testing.io, path, true) catch {};
    if (!try stand_in.setWritable(testing.io, path, false)) return error.SkipZigTest;
    const why = (try fixture.look(".")).read_only;
    try testing.expect(why == error.AccessDenied or why == error.PermissionDenied);
}
