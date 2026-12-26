//! Where files for an installed game are made before they go in the game's folder: a folder of the
//! launcher's in that folder, so on the same disk, which the settings name until it is gone. The game's
//! own files are touched only once the new ones are whole, and each is replaced in one step.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const copy = @import("copy.zig");
const disk = @import("disk.zig");
const installs = @import("install.zig");

const Job = installs.Install;

/// What the name of a stage starts with.
const own_name = "launcher";

pub const Stage = struct {
    job: *Job,
    /// The game's folder.
    game: []const u8,
    path: []const u8,

    /// Makes a stage in the game's folder. The names are those of a copy that isn't whole (`copy.zig`),
    /// so that the next launcher deletes one that is left.
    pub fn open(run: *installs.Run, game: []const u8) !Stage {
        const arena = run.job.arena();
        const io = run.job.io;
        const cwd = Io.Dir.cwd();
        var number: usize = 1;
        const path = while (true) : (number += 1) {
            const name = if (number == 1) own_name else try std.fmt.allocPrint(arena, own_name ++ " {d}", .{number});
            const path = try std.fs.path.join(arena, &.{ game, try std.mem.concat(arena, u8, &.{ name, copy.unfinished }) });
            cwd.access(io, path, .{}) catch |err| switch (err) {
                error.FileNotFound => break path,
                else => return err,
            };
        };
        try run.making(path);
        // It fails if the folder is there, so what `close` removes is only what this made.
        try cwd.createDir(io, path, .default_dir);
        return .{ .job = run.job, .game = game, .path = path };
    }

    /// Removes the stage and what is left on it, even once cancelled.
    pub fn close(stage: Stage) void {
        const io = stage.job.io;
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        Io.Dir.cwd().deleteTree(io, stage.path) catch stage.job.sendLast(.{ .left = stage.path });
    }

    /// Makes the folder `name` on the stage, and returns its path.
    pub fn folder(stage: Stage, name: []const u8) ![]const u8 {
        const path = try std.fs.path.join(stage.job.arena(), &.{ stage.path, copy.inside_first, name });
        try Io.Dir.cwd().createDirPath(stage.job.io, path);
        return path;
    }

    pub const Move = struct {
        /// The path of the file on the stage.
        from: []const u8,
        /// Its name in the game's folder. One that is there in another case keeps its own.
        name: []const u8,
    };

    /// Puts files in the game's folder. When one can't be, those before it are put back as they were. A
    /// cancel waits until it is over.
    pub fn place(stage: Stage, moves: []const Move) !void {
        const arena = stage.job.arena();
        const io = stage.job.io;
        const cwd = Io.Dir.cwd();
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        const before = try stage.folder("before");
        var game = try cwd.openDir(io, stage.game, .{ .iterate = true });
        defer game.close(io);

        const Placed = struct { path: []const u8, before: ?[]const u8 };
        var placed: std.ArrayList(Placed) = .empty;
        try placed.ensureTotalCapacity(arena, moves.len);
        errdefer while (placed.pop()) |file| {
            if (file.before) |old| disk.move(io, old, file.path) catch {} else cwd.deleteFile(io, file.path) catch {};
        };
        for (moves, 1..) |move, count| {
            const there = try spelling(arena, io, game, move.name);
            const path = try std.fs.path.join(arena, &.{ stage.game, there orelse move.name });
            // A copy, since the game's file has to stay in its place until the new one takes it. Nothing
            // can fail after the last.
            const old = if (there != null and count < moves.len) old: {
                const old = try std.fs.path.join(arena, &.{ before, move.name });
                try cwd.copyFile(path, cwd, old, io, .{});
                break :old old;
            } else null;
            try disk.move(io, move.from, path);
            placed.appendAssumeCapacity(.{ .path = path, .before = old });
        }
    }
};

/// Whether the folder `name` of the game's folder `game` is a stage that a launcher left.
pub fn isStage(io: Io, game: Io.Dir, name: []const u8) !bool {
    if (!std.mem.startsWith(u8, name, own_name) or !std.mem.endsWith(u8, name, copy.unfinished)) return false;
    return copy.isUnfinished(io, game, name) catch |err| switch (err) {
        // It is being deleted at this moment.
        error.FileNotFound => true,
        else => err,
    };
}

/// How `folder` spells the name of its file `name`. Null when it has none.
fn spelling(arena: Allocator, io: Io, folder: Io.Dir, name: []const u8) !?[]const u8 {
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| if (std.ascii.eqlIgnoreCase(entry.name, name)) return try arena.dupe(u8, entry.name);
    return null;
}

test Stage {
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const job: *Job = try .create(testing.allocator, io, null);
    defer job.destroy();
    const arena = job.arena();
    const game = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const stage: Stage = .{ .job = job, .game = game, .path = try std.fs.path.join(arena, &.{ game, "launcher" ++ copy.unfinished }) };
    try tmp.dir.createDir(io, "launcher" ++ copy.unfinished, .default_dir);
    try testing.expect(try copy.isUnfinished(io, tmp.dir, "launcher" ++ copy.unfinished));
    try testing.expect(try isStage(io, tmp.dir, "launcher" ++ copy.unfinished));
    const text = try stage.folder("text");
    var moves: [3]Stage.Move = undefined;
    for (&moves, [_][]const u8{ "WORDS", "NEW", "LAST" }) |*move, name| {
        move.* = .{ .from = try std.fs.path.join(arena, &.{ text, name }), .name = name };
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = move.from, .data = "new" });
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "words", .data = "old" });
    // A folder is where the last one goes, so what came before it goes back.
    try tmp.dir.createDirPath(io, "last/inside");
    try testing.expect(std.meta.isError(stage.place(&moves)));
    try testing.expectEqualStrings("old", try tmp.dir.readFileAlloc(io, "words", arena, .unlimited));
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "NEW", .{}));

    for (&moves) |move| try Io.Dir.cwd().writeFile(io, .{ .sub_path = move.from, .data = "new" });
    try tmp.dir.deleteTree(io, "last");
    try stage.place(&moves);
    stage.close();
    try testing.expectEqual(null, job.next());
    var names: std.ArrayList([]const u8) = .empty;
    var entries = tmp.dir.iterate();
    while (try entries.next(io)) |entry| {
        try names.append(arena, try arena.dupe(u8, entry.name));
        try testing.expectEqualStrings("new", try tmp.dir.readFileAlloc(io, entry.name, arena, .unlimited));
    }
    try testing.expectEqual(3, names.items.len);
    // It keeps the name that the folder had.
    for (names.items) |name| {
        if (std.mem.eql(u8, name, "words")) break;
    } else return error.TestExpectedName;
}
