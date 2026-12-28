//! Where files for an installed game are made before they go in the game's folder: a folder of the
//! launcher's in that folder, so on the same disk, which the settings name until it is gone. The game's
//! own files are touched only once the new ones are whole, and each is replaced in one step. A list on
//! the stage tells the next launcher which were, if this one stops in the middle (`putBack`).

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

    /// Removes the stage and what is left on it, even once cancelled. It stays when it holds files of the
    /// game that couldn't be put back.
    pub fn close(stage: Stage) void {
        const io = stage.job.io;
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        const list = std.fs.path.join(stage.job.arena(), &.{ stage.path, copy.inside_first, list_name }) catch return stage.job.sendLast(.{ .held = stage.path });
        if (Io.Dir.cwd().access(io, list, .{})) |_| return stage.job.sendLast(.{ .held = stage.path }) else |err| switch (err) {
            error.FileNotFound => {},
            else => return stage.job.sendLast(.{ .held = stage.path }),
        }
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

    /// Puts files in the game's folder. When one can't be, those before it are put back as they were: at
    /// once, or by `putBack` when the launcher stops here. A cancel waits until it is over.
    pub fn place(stage: Stage, moves: []const Move) !void {
        const arena = stage.job.arena();
        const io = stage.job.io;
        const cwd = Io.Dir.cwd();
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        const before = try stage.folder("before");
        var game = try cwd.openDir(io, stage.game, .{ .iterate = true });
        defer game.close(io);

        const theres = try arena.alloc(?[]const u8, moves.len);
        const list = try stage.listOf(game, moves, theres);
        const Placed = struct { path: []const u8, before: ?[]const u8 };
        var placed: std.ArrayList(Placed) = .empty;
        try placed.ensureTotalCapacity(arena, moves.len);
        errdefer {
            var whole = true;
            while (placed.pop()) |file| {
                if (file.before) |old| disk.move(io, old, file.path) catch {
                    whole = false;
                } else cwd.deleteFile(io, file.path) catch {
                    whole = false;
                };
            }
            // What couldn't be put back is for the next launcher.
            if (whole) cwd.deleteFile(io, list) catch {};
        }
        for (moves, theres, 1..) |move, there, count| {
            const path = try std.fs.path.join(arena, &.{ stage.game, there orelse move.name });
            // A copy, since the game's file has to stay in its place until the new one takes it. Nothing
            // can fail after the last.
            const old = if (there != null and count < moves.len) old: {
                const old = try std.fs.path.join(arena, &.{ before, there.? });
                try cwd.copyFile(path, cwd, old, io, .{});
                break :old old;
            } else null;
            try disk.move(io, move.from, path);
            placed.appendAssumeCapacity(.{ .path = path, .before = old });
        }
        // Without the last file on the stage, the list says that all are in place.
        cwd.deleteFile(io, list) catch {};
    }

    /// Writes the list of `moves`, and returns its path. `theres` gets how the game's folder spells each.
    fn listOf(stage: Stage, game: Io.Dir, moves: []const Move, theres: []?[]const u8) ![]const u8 {
        const arena = stage.job.arena();
        const io = stage.job.io;
        var text: std.ArrayList(u8) = .empty;
        for (moves, theres) |move, *there| {
            there.* = try spelling(arena, io, game, move.name);
            const from = move.from[stage.path.len + 1 ..];
            try text.print(arena, "{s}\t{s}\t{s}\n", .{ if (there.* != null) replaces else adds, from, there.* orelse move.name });
        }
        try text.appendSlice(arena, list_end);
        const path = try std.fs.path.join(arena, &.{ stage.path, copy.inside_first, list_name });
        errdefer Io.Dir.cwd().deleteFile(io, path) catch {};
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text.items });
        return path;
    }
};

/// The list on the stage has a line for each file: what it does to the game's folder, where it is on the
/// stage, and its name in the game's folder. The last line says that the list is whole.
const list_name = "placing.txt";
const list_end = "end\n";
const adds = "adds";
const replaces = "replaces";
const max_list = 64 * 1024;

/// Puts the game's own files back where the launcher stopped while it put the new ones in place, so that
/// the game has none of the new ones or all of them. `path` is the stage that it left. It can be stopped
/// too, and called again.
pub fn putBack(arena: Allocator, io: Io, path: []const u8) !void {
    const cwd = Io.Dir.cwd();
    const text = disk.readFile(io, cwd, try std.fs.path.join(arena, &.{ path, copy.inside_first, list_name }), arena, .limited(max_list)) catch |err| return switch (err) {
        error.FileNotFound => {},
        else => err,
    };
    // Nothing is placed before the list is whole.
    const files = std.mem.cutSuffix(u8, text, list_end) orelse return;
    const last = std.mem.findScalarLast(u8, std.mem.trimEnd(u8, files, "\n"), '\n');
    if (!try isOnStage(arena, io, path, if (last) |at| files[at + 1 ..] else files)) return;
    var lines = std.mem.tokenizeScalar(u8, files, '\n');
    while (lines.next()) |line| {
        if (try isOnStage(arena, io, path, line)) continue;
        var parts = std.mem.splitScalar(u8, line, '\t');
        const what = parts.first();
        _ = parts.next();
        const name = parts.rest();
        // It only ever names files that are directly in the game's folder.
        if (name.len == 0 or std.mem.findAny(u8, name, "/\\") != null or std.mem.eql(u8, name, "..")) return error.BadList;
        const own = try std.fs.path.join(arena, &.{ std.fs.path.dirname(path).?, name });
        if (std.mem.eql(u8, what, adds)) {
            cwd.deleteFile(io, own) catch |err| if (err != error.FileNotFound) return err;
            continue;
        }
        disk.move(io, try std.fs.path.join(arena, &.{ path, copy.inside_first, "before", name }), own) catch |err| switch (err) {
            // It is back already.
            error.FileNotFound => {},
            else => return err,
        };
    }
}

/// Whether the file of this line of the list hasn't left the stage.
fn isOnStage(arena: Allocator, io: Io, path: []const u8, line: []const u8) !bool {
    var parts = std.mem.splitScalar(u8, std.mem.trimEnd(u8, line, "\n"), '\t');
    _ = parts.first();
    const from = parts.next() orelse return error.BadList;
    if (parts.next() == null) return error.BadList;
    Io.Dir.cwd().access(io, try std.fs.path.join(arena, &.{ path, from }), .{}) catch |err| return switch (err) {
        error.FileNotFound => false,
        else => err,
    };
    return true;
}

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

test "a launcher that stops while it puts files in place leaves the game with its own" {
    const io = testing.io;
    // How many of the three files had left the stage when it stopped.
    for (0..4) |moved| for ([_]bool{ false, true }) |cut| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const job: *Job = try .create(testing.allocator, io, null);
        defer job.destroy();
        const arena = job.arena();
        const game = try tmp.dir.realPathFileAlloc(io, ".", arena);
        const stage: Stage = .{ .job = job, .game = game, .path = try std.fs.path.join(arena, &.{ game, "launcher" ++ copy.unfinished }) };
        const text = try stage.folder("text");
        const before = try stage.folder("before");
        const names = [_][]const u8{ "WORDS", "NEW", "LAST" };
        var moves: [names.len]Stage.Move = undefined;
        for (&moves, names) |*move, name| {
            move.* = .{ .from = try std.fs.path.join(arena, &.{ text, name }), .name = name };
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = move.from, .data = "new" });
        }
        for ([_][]const u8{ "words", "last" }) |name| try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "old" });
        // What `place` does up to there.
        var theres: [names.len]?[]const u8 = undefined;
        const opened = try tmp.dir.openDir(io, ".", .{ .iterate = true });
        defer opened.close(io);
        const list = try stage.listOf(opened, &moves, &theres);
        try testing.expectEqualStrings("words", theres[0].?);
        if (moved > 0) try tmp.dir.copyFile("words", Io.Dir.cwd(), try std.fs.path.join(arena, &.{ before, "words" }), io, .{});
        for (moves[0..moved], theres[0..moved]) |move, there| try disk.move(io, move.from, try std.fs.path.join(arena, &.{ game, there orelse move.name }));
        if (cut and moved == 0) try Io.Dir.cwd().writeFile(io, .{ .sub_path = list, .data = "replaces\ttext" });

        // What it holds of the game isn't deleted.
        stage.close();
        try testing.expect(job.next().? == .held);

        // Again, as after a launcher that was stopped once more.
        for (0..2) |_| try putBack(arena, io, stage.path);
        const expected: []const u8 = if (moved == names.len) "new" else "old";
        for ([_][]const u8{ "words", "last" }) |name| try testing.expectEqualStrings(expected, try tmp.dir.readFileAlloc(io, name, arena, .unlimited));
        try testing.expectEqual(moved == names.len, !std.meta.isError(tmp.dir.access(io, "NEW", .{})));
    };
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
