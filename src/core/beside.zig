//! The engine that comes with an installed game: its program is in the game's folder, or in the folder
//! above, as when the engine's archive was unpacked and the game installed in a folder inside it.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const disk = @import("disk.zig");
const engines = @import("engines.zig");
const contract = @import("game.zig");
const Game = contract.Game;
const corner_name = @import("mod_place.zig").corner_name;
const stand_in = @import("stand_in.zig");

pub const Beside = struct {
    /// The full path of the program.
    program: []const u8,
    /// What it said when it was asked for its version.
    answer: engines.Answer,

    /// A copy in `arena`.
    pub fn dupe(beside: Beside, arena: Allocator) Allocator.Error!Beside {
        return .{ .program = try arena.dupe(u8, beside.program), .answer = try beside.answer.dupe(arena) };
    }
};

/// The program of `game`'s engine that comes with the game installed in `folder`, a full path. The one
/// in the game's folder comes first, unless only the one above can be used. Null when there is none.
///
/// A program is run to ask for its version, so it needs the engine's own name, and is left alone when
/// it is on a disc or came with a mod.
pub fn find(arena: Allocator, io: Io, game: *const Game, folder: []const u8) contract.InspectError!?Beside {
    const name = try std.mem.concat(arena, u8, &.{ game.engine.program, builtin.target.exeFileExt() });
    var first: ?Beside = null;
    var in_mod: ?bool = null;
    for ([_]?[]const u8{ folder, std.fs.path.dirname(folder) }) |place| {
        const program = try std.fs.path.join(arena, &.{ place orelse continue, name });
        if (!try isInstalled(io, program)) continue;
        if (in_mod == null) in_mod = try isInAnother(arena, io, game, folder);
        if (in_mod.?) return null;
        const found: Beside = .{ .program = program, .answer = try engines.ask(arena, io, game.engine, program) };
        if (found.answer == .version) return found;
        if (first == null) first = found;
    }
    return first;
}

/// Whether `path` is a file, and not one of a disc. A folder can have the engine's name too.
fn isInstalled(io: Io, path: []const u8) Io.Cancelable!bool {
    const file = Io.Dir.cwd().openFile(io, path, .{}) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => false,
    };
    defer file.close(io);
    const stat = file.stat(io) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => false,
    };
    return stat.kind == .file and !disk.isOptical(file);
}

/// Whether `folder` is inside the folder of another installed game. A game keeps its mods in its folder,
/// so what is there came with one.
fn isInAnother(arena: Allocator, io: Io, game: *const Game, folder: []const u8) contract.InspectError!bool {
    var above = folder;
    while (std.fs.path.dirname(above)) |parent| : (above = parent) {
        const found = try game.inspect(arena, io, parent, null);
        // It also finds a game in a folder of the one it looks at, such as this one.
        if (found == .installed and std.mem.eql(u8, found.installed, parent)) return true;
    }
    return false;
}

const testing = std.testing;

/// The program of the stand-in engine, with folders beside it for the games.
const Fixture = struct {
    program: stand_in.Program,

    fn init(name: []const u8) !Fixture {
        var program: stand_in.Program = try .create(name);
        errdefer program.destroy();
        try program.reply("version", .{ .stdout = "engine 1.1.0\n" });
        return .{ .program = program };
    }

    fn makeGame(fixture: *Fixture, folder: []const u8) !void {
        try fixture.program.tmp.dir.createDirPath(testing.io, folder);
        const file = try std.fs.path.join(fixture.program.arena(), &.{ folder, "game.dat" });
        try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = "" });
    }

    /// Looks for the engine with the game in `folder`.
    fn find(fixture: *Fixture, folder: []const u8) !?Beside {
        const arena = fixture.program.arena();
        return module.find(arena, testing.io, &stand_in.game, try std.fs.path.resolve(arena, &.{ fixture.program.folder, folder }));
    }

    fn expectNotRun(fixture: *Fixture) !void {
        try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "arguments.txt", .{}));
    }
};
const module = @This();

test "the engine is found in the game's folder and in the one above, no farther" {
    var fixture: Fixture = try .init("engine");
    defer fixture.program.destroy();
    try fixture.makeGame("inside/deeper");
    try testing.expectEqual(null, try fixture.find("inside/deeper"));
    try fixture.expectNotRun();
    try fixture.makeGame("inside");
    for ([_][]const u8{ "inside", "." }) |folder| {
        const found = (try fixture.find(folder)).?;
        try testing.expectEqualStrings(fixture.program.path, found.program);
        try testing.expectFmt("1.1.0", "{f}", .{found.answer.version});
    }
    try testing.expectEqualStrings("--version\n", try fixture.program.arguments());
}

test "a program that can't be used is found with the reason, unless the one above can" {
    var fixture: Fixture = try .init("engine");
    defer fixture.program.destroy();
    try fixture.makeGame("game");
    try fixture.program.reply("version", .{ .stdout = "engine 1.0.2\n" });
    try testing.expectFmt("1.0.2", "{f}", .{(try fixture.find("game")).?.answer.too_old});
    try fixture.program.reply("version", .{ .stdout = "something else\n" });
    try testing.expectEqual(engines.Answer.stranger, (try fixture.find("game")).?.answer);

    // This one can't be run at all.
    const own = "game/engine" ++ comptime builtin.target.exeFileExt();
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = own, .data = "made up" });
    const found = (try fixture.find("game")).?;
    try testing.expect(found.answer == .unstartable);
    try testing.expectEqualStrings("game", std.fs.path.basename(std.fs.path.dirname(found.program).?));
    try fixture.program.reply("version", .{ .stdout = "engine 1.1.0\n" });
    try testing.expectEqualStrings(fixture.program.path, (try fixture.find("game")).?.program);
}

test "only a file with the engine's own name counts" {
    var fixture: Fixture = try .init("engine-setup");
    defer fixture.program.destroy();
    try fixture.makeGame("game");
    try fixture.program.tmp.dir.createDirPath(testing.io, "engine" ++ comptime builtin.target.exeFileExt());
    try testing.expectEqual(null, try fixture.find("game"));
    try fixture.expectNotRun();
}

test "a program that came with a mod isn't run" {
    var fixture: Fixture = try .init("engine");
    defer fixture.program.destroy();
    try fixture.makeGame(".");
    // The program is in the folder of a mod that holds a whole game, inside the player's game, or in one
    // that the launcher was putting there.
    inline for (.{ "mods/one", "mods/" ++ corner_name ++ "/new/one" }) |mod| {
        try fixture.makeGame(mod);
        const copy = mod ++ "/engine" ++ comptime builtin.target.exeFileExt();
        try fixture.program.tmp.dir.copyFile(std.fs.path.basename(fixture.program.path), fixture.program.tmp.dir, copy, testing.io, .{});
        try testing.expectEqual(null, try fixture.find(mod));
        try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, mod ++ "/arguments.txt", .{}));
        try fixture.expectNotRun();
    }
}
