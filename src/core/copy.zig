//! Copying the folder of a game into a new folder, which the launcher makes. The copy is whole or it
//! isn't there: it is made in a folder with an ending of its own, where nothing finds a game, and
//! takes its place once every file is in it. What a copy that stops had made is removed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const DataFolder = @import("data_folder.zig").DataFolder;
const disk = @import("disk.zig");
const Job = @import("job.zig").Job;
const mark = @import("mark.zig");
const corner_name = @import("mod_place.zig").corner_name;
const Mods = @import("mods.zig").Description;
const paths = @import("paths.zig");
const isStage = @import("stage.zig").isStage;
const stand_in = @import("stand_in.zig");

pub const Event = union(enum) {
    /// A question, for the settings to name this folder before it is made (`leftovers.zig`). The copy
    /// goes on once it is answered.
    making: []const u8,
    /// The files are counted, or some were copied.
    progress: Progress,
    /// The copy is whole, in this folder. Even a copy that was cancelled too late sends it.
    done: struct { folder: []const u8, origin: ?disk.Origin },
    /// Nothing was written.
    no_room: struct { needed: u64, free: u64 },
    failed: Failure,
    /// The copy stopped, and this folder, which it had made, couldn't be removed.
    left: []const u8,
};

/// In bytes.
pub const Progress = struct { done: u64, total: u64 };

/// What the copy was at when it failed: a file or a folder, by its full path.
pub const Failure = struct { path: []const u8, err: anyerror };

pub const Copy = Job(Event, void);

pub const Command = struct {
    /// The folder to copy: a full path, as the next one.
    from: []const u8,
    /// The folder to make the copy in. It is made if it isn't there.
    parent: []const u8,
    /// The launcher's own folder, or null when it has none. No copy goes in what it reserves.
    data: ?DataFolder,
    /// How the game has mods, or null when it has none. What the launcher left in their folder isn't
    /// copied.
    mods: ?*const Mods = null,
    /// The name of the copy's own folder. When it is taken, the copy gets a number after it.
    name: []const u8,
    /// The room to leave on the disk, in bytes: the disk may hold the files in larger pieces than
    /// they are, and the game needs room for what it writes.
    margin: u64 = 100_000_000,
};

/// What the folder of a copy that isn't whole has after its name.
pub const unfinished = ".partial";
/// Where the files go in that folder. A game is looked for in a folder and in those directly in it,
/// so it isn't found this far down if the launcher stops halfway.
pub const inside_first = "unfinished";
const inside = inside_first ++ std.fs.path.sep_str ++ "copy";

/// What `pour` needs of a buffer.
pub const buffer_size = 1024 * 1024;
/// How many bytes are copied between two events.
pub const step = 8 * buffer_size;

/// Whether the folder `name` of `parent` holds what a copy that isn't whole does, and nothing else.
pub fn isUnfinished(io: Io, parent: Io.Dir, name: []const u8) !bool {
    if (!std.mem.endsWith(u8, name, unfinished)) return false;
    const folder = try parent.openDir(io, name, .{ .iterate = true, .follow_symlinks = false });
    defer folder.close(io);
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| if (!std.mem.eql(u8, entry.name, inside_first)) return false;
    return true;
}

/// The job's work. What `command` points at must live as long as the job.
pub fn run(job: *Copy, command: Command) Io.Cancelable!void {
    var work: Work = .{ .job = job, .command = command, .at = command.from };
    work.copy() catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        // The interface was told.
        error.NoRoom => {},
        else => |other| try job.send(.{ .failed = .{ .path = work.at, .err = other } }),
    };
}

/// Copies what `from` holds into `to`. Before the first bytes and after each piece it calls
/// `context.poured` with how many bytes were copied, which can stop it with an error.
pub fn pour(io: Io, from: Io.File, to: Io.File, buffer: []u8, context: anytype) !void {
    try context.poured(0);
    while (true) {
        const read = from.readStreaming(io, &.{buffer}) catch |err| switch (err) {
            error.EndOfStream => return,
            else => |other| return other,
        };
        try to.writeStreamingAll(io, buffer[0..read]);
        try context.poured(read);
    }
}

const Work = struct {
    job: *Copy,
    command: Command,
    /// What it is working on, for `Failure`.
    at: []const u8,
    progress: Progress = .{ .done = 0, .total = 0 },
    /// The bytes copied when the last event was sent.
    told: u64 = 0,

    const File = struct { path: []const u8, stat: Io.File.Stat };

    fn copy(work: *Work) !void {
        const job = work.job;
        const arena = job.arena();
        const io = job.io;
        const cwd = Io.Dir.cwd();
        const command = work.command;

        var from = try cwd.openDir(io, command.from, .{ .iterate = true });
        defer from.close(io);
        var folders: std.ArrayList([]const u8) = .empty;
        var files: std.ArrayList(File) = .empty;
        try work.list(from, &folders, &files);

        work.at = command.parent;
        if (try paths.isIn(job.gpa, command.parent, command.from)) return error.InsideItself;
        if (command.data) |data| if (try data.reserves(arena, io, command.parent)) return error.Reserved;
        try cwd.createDirPath(io, command.parent);
        if (try disk.free(job.gpa, command.parent)) |free| {
            const needed = work.progress.total +| command.margin;
            if (free < needed) {
                try job.send(.{ .no_room = .{ .needed = needed, .free = free } });
                return error.NoRoom;
            }
        }
        try job.send(.{ .progress = work.progress });

        const to = try work.freeFolder();
        const partial = try std.mem.concat(arena, u8, &.{ to, unfinished });
        work.at = partial;
        try job.ask(.{ .making = partial });
        // It fails if the folder is there, so what is removed below is only what this made.
        try cwd.createDir(io, partial, .default_dir);
        {
            errdefer work.remove(partial);
            const files_folder = try std.fs.path.join(arena, &.{ partial, inside });
            try cwd.createDirPath(io, files_folder);
            {
                // Closed before the folder is renamed, or removed.
                var into = try cwd.openDir(io, files_folder, .{});
                defer into.close(io);
                for (folders.items) |folder| {
                    work.at = try std.fs.path.join(arena, &.{ to, folder });
                    try into.createDir(io, folder, .default_dir);
                }
                const buffer = try job.gpa.alloc(u8, buffer_size);
                defer job.gpa.free(buffer);
                for (files.items) |file| {
                    work.at = try std.fs.path.join(arena, &.{ command.from, file.path });
                    try work.copyFile(from, into, file, buffer);
                }
            }
            work.at = to;
            try disk.move(job.io, files_folder, to);
        }
        // The game is there now: a cancel is too late, and must not hide it.
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        job.sendLast(.{ .done = .{ .folder = to, .origin = disk.originAt(io, to) catch null } });
        // Only two empty folders are left of it.
        work.remove(partial);
    }

    /// Lists what is in `from`, each folder before what it holds, and adds up the files.
    fn list(work: *Work, from: Io.Dir, folders: *std.ArrayList([]const u8), files: *std.ArrayList(File)) !void {
        const arena = work.job.arena();
        const io = work.job.io;
        const corner = if (work.command.mods) |mods| try std.fs.path.join(arena, &.{ mods.folder, corner_name }) else null;
        var walker = try from.walkSelectively(work.job.gpa);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            try work.job.check();
            const path = try arena.dupe(u8, entry.path);
            // The folder of the mods can be spelled in another case.
            if (corner) |left_out| if (std.ascii.eqlIgnoreCase(path, left_out)) continue;
            if (entry.kind == .directory) {
                // What was being added to the game, which a launcher that was stopped left.
                if (std.fs.path.dirname(path) == null and try isStage(io, from, path)) continue;
                try walker.enter(io, entry);
                try folders.append(arena, path);
                continue;
            }
            work.at = try std.fs.path.join(arena, &.{ work.command.from, path });
            // Its copy would pass for a whole game.
            if (std.mem.eql(u8, path, mark.name)) return error.Unfinished;
            // The file a link points at is copied in the link's place.
            const stat = try from.statFile(io, path, .{});
            // A link to a folder may lead anywhere, even back here.
            if (stat.kind == .directory) return error.LinkToFolder;
            if (stat.kind != .file) return error.NotAFile;
            try files.append(arena, .{ .path = path, .stat = stat });
            work.progress.total += stat.size;
        }
    }

    /// A folder that isn't there yet, nor the one the copy is made in.
    fn freeFolder(work: *Work) ![]const u8 {
        const arena = work.job.arena();
        const command = work.command;
        var number: usize = 1;
        while (true) : (number += 1) {
            const name = if (number == 1) command.name else try std.fmt.allocPrint(arena, "{s} {d}", .{ command.name, number });
            const path = try std.fs.path.join(arena, &.{ command.parent, name });
            const partial = try std.mem.concat(arena, u8, &.{ path, unfinished });
            work.at = path;
            if (try work.isFree(path) and try work.isFree(partial)) return path;
        }
    }

    fn isFree(work: *Work, path: []const u8) !bool {
        Io.Dir.cwd().access(work.job.io, path, .{}) catch |err| return switch (err) {
            error.FileNotFound => true,
            else => err,
        };
        return false;
    }

    /// Copies what a file holds and when it was changed. Its rights are the ones a new file gets: the
    /// game writes to its files, and those of a disc or of another user can't be written to.
    fn copyFile(work: *Work, from: Io.Dir, into: Io.Dir, file: File, buffer: []u8) !void {
        const io = work.job.io;
        var source = try from.openFile(io, file.path, .{});
        defer source.close(io);
        var target = try into.createFile(io, file.path, .{ .exclusive = true, .permissions = permissions(file.stat) });
        defer target.close(io);
        try pour(io, source, target, buffer, work);
        // The copy is as good without it.
        target.setTimestamps(io, .{ .modify_timestamp = .{ .new = file.stat.mtime } }) catch |err| if (err == error.Canceled) return error.Canceled;
    }

    /// Called by `pour`.
    pub fn poured(work: *Work, count: usize) !void {
        try work.job.check();
        work.progress.done += count;
        if (work.progress.done - work.told < step) return;
        work.told = work.progress.done;
        try work.job.send(.{ .progress = work.progress });
    }

    fn permissions(stat: Io.File.Stat) Io.File.Permissions {
        if (!Io.File.Permissions.has_executable_bit) return .default_file;
        return if (stat.permissions.toMode() & 0o100 != 0) .executable_file else .default_file;
    }

    /// Removes the folder `partial`, which this copy made, even once cancelled.
    fn remove(work: *Work, partial: []const u8) void {
        const io = work.job.io;
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        Io.Dir.cwd().deleteTree(io, partial) catch work.job.sendLast(.{ .left = partial });
    }
};

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    memory: std.heap.ArenaAllocator,
    root: []const u8,
    job: *Copy,

    /// A folder named `game` to copy.
    fn create() !Fixture {
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        const root = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        try tmp.dir.createDirPath(testing.io, "game/mods/empty");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "game/game.dat", .data = "the game" });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "game/mods/one.txt", .data = "a mod" });
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "game/nothing", .data = "" });
        return .{ .tmp = tmp, .root = root, .memory = memory, .job = try .create(testing.allocator, testing.io, null) };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.job.destroy();
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        return std.fs.path.join(fixture.memory.allocator(), &.{ fixture.root, name });
    }

    fn start(fixture: *Fixture, parent: []const u8, margin: u64) !void {
        try fixture.job.start(run, .{Command{ .from = try fixture.path("game"), .parent = try fixture.path(parent), .data = .{ .path = try fixture.path("data") }, .name = "game", .margin = margin }});
    }

    /// The next event that is neither progress nor the question, or null once the job is over.
    fn wait(fixture: *Fixture) !?Event {
        for (0..4000) |_| {
            while (fixture.job.next()) |event| switch (event) {
                .progress => {},
                .making => |folder| {
                    try testing.expect(std.mem.endsWith(u8, folder, unfinished));
                    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, folder, .{}));
                    fixture.job.answer({});
                },
                else => return event,
            };
            if (fixture.job.isOver()) return null;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    fn expectFile(fixture: *Fixture, name: []const u8, text: []const u8) !void {
        try testing.expectEqualStrings(text, try fixture.tmp.dir.readFileAlloc(testing.io, name, fixture.memory.allocator(), .unlimited));
    }

    fn expectEntries(fixture: *Fixture, name: []const u8, expected: []const []const u8) !void {
        var folder = try fixture.tmp.dir.openDir(testing.io, name, .{ .iterate = true });
        defer folder.close(testing.io);
        var entries = folder.iterate();
        var count: usize = 0;
        while (try entries.next(testing.io)) |entry| : (count += 1) {
            for (expected) |known| {
                if (std.mem.eql(u8, known, entry.name)) break;
            } else {
                std.debug.print("unexpected: {s}\n", .{entry.name});
                return error.TestUnexpectedResult;
            }
        }
        try testing.expectEqual(expected.len, count);
    }
};

test "a copy has every file and folder, and says how far it is in bytes" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // A file that can't be written to, as those of a disc, gives one that can.
    const old: Io.Timestamp = .fromNanoseconds(1_000_000_000 * std.time.ns_per_s);
    {
        const file = try fixture.tmp.dir.openFile(testing.io, "game/game.dat", .{ .mode = .read_write });
        defer file.close(testing.io);
        try file.setTimestamps(testing.io, .{ .modify_timestamp = .{ .new = old } });
    }
    if (@import("builtin").os.tag != .windows) try fixture.tmp.dir.setFilePermissions(testing.io, "game/game.dat", .fromMode(0o444), .{});

    try fixture.start("other/place", 0);
    var total: ?u64 = null;
    const done = while (true) {
        if (fixture.job.next()) |event| switch (event) {
            .progress => |progress| total = progress.total,
            .making => fixture.job.answer({}),
            .done => |path| break path,
            else => return error.TestUnexpectedResult,
        };
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    };
    try testing.expectEqual(13, total);
    try testing.expect(try paths.same(testing.allocator, try fixture.path("other/place/game"), done.folder));
    try testing.expectEqual(null, try fixture.wait());

    try fixture.expectEntries("other/place", &.{"game"});
    // The settings keep which folder it made.
    try testing.expectEqual(try disk.originAt(testing.io, done.folder), done.origin);
    try fixture.expectEntries("other/place/game", &.{ "game.dat", "mods", "nothing" });
    try fixture.expectEntries("other/place/game/mods", &.{ "one.txt", "empty" });
    try fixture.expectFile("other/place/game/game.dat", "the game");
    try fixture.expectFile("other/place/game/mods/one.txt", "a mod");
    const copied = try fixture.tmp.dir.statFile(testing.io, "other/place/game/game.dat", .{});
    try testing.expectEqual(old.nanoseconds, copied.mtime.nanoseconds);
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "other/place/game/game.dat", .data = "changed" });
    try fixture.expectFile("game/game.dat", "the game");
}

test "what a change of the mods or a completion left isn't copied" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    for ([_][]const u8{ "game/mods/.launcher/new/two", "game/other/.launcher", "game/launcher.partial/unfinished/text", "game/launcher 2.partial", "game/launcher 3.partial/mine" }) |name| try fixture.tmp.dir.createDirPath(testing.io, name);
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/mods/.launcher/new/two/a.shp", .data = "half a mod" });
    var mods = stand_in.game.mods.?.*;
    mods.folder = "MODS";
    try fixture.job.start(run, .{Command{ .from = try fixture.path("game"), .parent = try fixture.path("copies"), .data = null, .mods = &mods, .name = "game", .margin = 0 }});
    try testing.expect((try fixture.wait()).? == .done);
    try fixture.expectEntries("copies/game/mods", &.{ "empty", "one.txt" });
    try fixture.expectEntries("copies/game/other", &.{".launcher"});
    // The player's own folder has something else in it.
    try fixture.expectEntries("copies/game", &.{ "game.dat", "mods", "nothing", "other", "launcher 3.partial" });
}

test "a copy never goes over what is there" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.tmp.dir.createDir(testing.io, "game 2.partial", .default_dir);
    try fixture.start("", 0);
    try testing.expect(std.mem.endsWith(u8, (try fixture.wait()).?.done.folder, "game 3"));
    try testing.expectEqual(null, try fixture.wait());
    try fixture.expectEntries(".", &.{ "game", "game 2.partial", "game 3" });
}

test "a disk without enough room is refused before anything is written" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.tmp.dir.createDir(testing.io, "other", .default_dir);
    try fixture.start("other", 1 << 62);
    const room = (try fixture.wait()).?.no_room;
    try testing.expectEqual((1 << 62) + 13, room.needed);
    try testing.expect(room.free < room.needed);
    try testing.expectEqual(null, try fixture.wait());
    try fixture.expectEntries("other", &.{});
}

test "a copy that is cancelled leaves nothing" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.tmp.dir.createDir(testing.io, "other", .default_dir);
    {
        // Large enough for the cancel to come while it is copied.
        const large = try fixture.tmp.dir.createFile(testing.io, "game/large.dat", .{});
        defer large.close(testing.io);
        try large.setLength(testing.io, 1 << 30);
    }
    try fixture.start("other", 0);
    while (true) {
        if (fixture.job.next()) |event| switch (event) {
            .progress => |progress| if (progress.done > 0) break,
            .making => fixture.job.answer({}),
            else => return error.TestUnexpectedResult,
        };
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    // While it is copied, no folder has the copy's name, and none looks like the game.
    try fixture.expectEntries("other", &.{"game.partial"});
    try fixture.expectEntries("other/game.partial", &.{"unfinished"});
    const looked = try stand_in.game.inspect(fixture.memory.allocator(), testing.io, try fixture.path("other/game.partial/unfinished"), null);
    try testing.expect(looked == .missing);
    fixture.job.cancel();
    try testing.expectEqual(null, try fixture.wait());
    try fixture.expectEntries("other", &.{});
}

test "a copy that can't be made says what stopped it" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.start("game/mods", 0);
    try testing.expectEqual(error.InsideItself, (try fixture.wait()).?.failed.err);
    try testing.expectEqual(null, try fixture.wait());
    try fixture.expectEntries("game", &.{ "game.dat", "mods", "nothing" });
}

test "what an install or a deletion left isn't copied" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/" ++ mark.name, .data = "" });
    try fixture.start("other", 0);
    try testing.expectEqual(error.Unfinished, (try fixture.wait()).?.failed.err);
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "other", .{}));
}

test "a game with a link to a folder in it isn't copied, and the link is named" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try stand_in.linkFolder(testing.io, try fixture.path("game/mods"), try fixture.path("game/linked"));
    try fixture.start("other", 0);
    const failed = (try fixture.wait()).?.failed;
    try testing.expectEqual(error.LinkToFolder, failed.err);
    try testing.expect(try paths.same(testing.allocator, try fixture.path("game/linked"), failed.path));
    try testing.expectEqual(null, try fixture.wait());
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "other", .{}));
}

test "a link to a file is copied as the file" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // Windows lets only some users make links.
    fixture.tmp.dir.symLink(testing.io, "game.dat", "game/link.dat", .{}) catch return error.SkipZigTest;
    try fixture.start("other", 0);
    try testing.expect((try fixture.wait()).? == .done);
    try fixture.expectFile("other/game/link.dat", "the game");
}
