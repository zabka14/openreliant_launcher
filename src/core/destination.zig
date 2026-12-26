//! The folder to install a game in: what is there already, whether it can be written to, and whether
//! its disk has the room.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const condition = @import("condition.zig");
const DataFolder = @import("data_folder.zig").DataFolder;
const contract = @import("game.zig");
const Game = contract.Game;
const disk = @import("disk.zig");
const paths = @import("paths.zig");
const stand_in = @import("stand_in.zig");

/// The room to leave on the disk, in bytes: the disk may hold the files in larger pieces than they are,
/// and the game needs room for what it writes.
pub const margin = 200_000_000;

/// What a folder is like, to install in.
pub const Found = union(enum) {
    /// Nothing is there, or an empty folder.
    free,
    /// It holds files, and not the game.
    filled,
    /// An install into it didn't end. The next one goes over what is there.
    unfinished,
    /// It holds the game.
    game,
    /// It is in the launcher's own data, which the launcher replaces and deletes.
    reserved,
    /// Nothing can be written there, for this reason.
    unwritable: anyerror,
    /// Its disk lacks room: both in bytes.
    no_room: struct { needed: u64, free: u64 },

    /// Whether the game can be installed there.
    pub fn allows(found: Found) bool {
        return switch (found) {
            .free, .filled, .unfinished => true,
            .game, .reserved, .unwritable, .no_room => false,
        };
    }
};

pub const Question = struct {
    game: *const Game,
    /// The launcher's own folder, or null when it has none.
    data: ?DataFolder,
    /// The folders of the installations whose install didn't end.
    unfinished: []const []const u8,
    /// How many bytes the install writes. Null when it isn't known yet.
    room: ?u64,

    fn isUnfinished(question: Question, arena: Allocator, path: []const u8) Allocator.Error!bool {
        for (question.unfinished) |folder| if (try paths.same(arena, folder, path)) return true;
        return false;
    }
};

/// Looks at the folder `path`, a full path, and leaves nothing in it.
pub fn look(arena: Allocator, io: Io, question: Question, path: []const u8) contract.InspectError!Found {
    return lookIn(arena, io, question, path) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => |other| other,
        else => |other| .{ .unwritable = other },
    };
}

fn lookIn(arena: Allocator, io: Io, question: Question, path: []const u8) !Found {
    if (question.data) |data| if (try data.reserves(arena, io, path)) return .reserved;
    const unfinished = try question.isUnfinished(arena, path);
    var found: Found = if (unfinished) .unfinished else .free;
    // What the install writes over gives its room back.
    var regained: u64 = 0;
    if (Io.Dir.cwd().openDir(io, path, .{ .iterate = true })) |opened| {
        var folder = opened;
        defer folder.close(io);
        if (!unfinished) {
            const inspection = try question.game.inspect(arena, io, path, null);
            if (inspection == .installed and std.mem.eql(u8, inspection.installed, path)) return .game;
        }
        var entries = folder.iterate();
        while (try entries.next(io)) |entry| {
            if (!unfinished) {
                found = .filled;
                break;
            }
            if (entry.kind == .file) regained += (try folder.statFile(io, entry.name, .{})).size;
        }
        try condition.tryWriting(io, path);
    } else |err| switch (err) {
        // It is made, and tried, when the install starts.
        error.FileNotFound => {},
        else => |other| return other,
    }
    const room = question.room orelse return found;
    const needed = room +| margin;
    const free = try disk.free(arena, try nearest(io, path)) orelse return found;
    if (free +| regained < needed) return .{ .no_room = .{ .needed = needed, .free = free } };
    return found;
}

/// The folder `path`, or the first above it that is there.
fn nearest(io: Io, path: []const u8) Io.Cancelable![]const u8 {
    var place = path;
    while (true) {
        if (Io.Dir.cwd().access(io, place, .{})) |_| return place else |err| if (err == error.Canceled) return error.Canceled;
        place = std.fs.path.dirname(place) orelse return place;
    }
}

pub const Ready = union(enum) {
    /// The folder is there and can be written to. `made` says that it wasn't there before.
    ready: struct { made: bool },
    refused: Found,
};

/// Looks at the folder `path` again, and makes it if it isn't there.
pub fn prepare(arena: Allocator, io: Io, question: Question, path: []const u8) contract.InspectError!Ready {
    const found = try look(arena, io, question, path);
    if (!found.allows()) return .{ .refused = found };
    const made = make(io, path) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => |other| return .{ .refused = .{ .unwritable = other } },
    };
    return .{ .ready = .{ .made = made } };
}

/// Makes the folder and tries to write in it. Returns whether it made it.
fn make(io: Io, path: []const u8) !bool {
    const cwd = Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |parent| try cwd.createDirPath(io, parent);
    const made = if (cwd.createDir(io, path, .default_dir)) |_| true else |err| switch (err) {
        error.PathAlreadyExists => false,
        else => |other| return other,
    };
    errdefer if (made) discard(io, path);
    try condition.tryWriting(io, path);
    return made;
}

/// Removes the folder `path`, which `prepare` made and nothing was put in. One that holds something
/// stays.
pub fn discard(io: Io, path: []const u8) void {
    Io.Dir.cwd().deleteDir(io, path) catch {};
}

/// The folder to propose in `parent`: one with the game's name, and a number after it where that one is
/// taken. An install that didn't end is taken up where it was.
pub fn propose(arena: Allocator, io: Io, question: Question, parent: []const u8) contract.InspectError![]const u8 {
    var number: usize = 1;
    while (true) : (number += 1) {
        const name = if (number == 1) question.game.folder else try std.fmt.allocPrint(arena, "{s} {d}", .{ question.game.folder, number });
        const path = try std.fs.path.join(arena, &.{ parent, name });
        if (try question.isUnfinished(arena, path) or try isEmpty(io, path)) return path;
    }
}

/// Whether nothing is at `path`, or an empty folder. An error that says nothing of a folder there
/// counts as nothing, so that `propose` ends: looking at the folder then tells what is wrong.
fn isEmpty(io: Io, path: []const u8) Io.Cancelable!bool {
    var folder = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        error.NotDir, error.AccessDenied, error.PermissionDenied => false,
        else => true,
    };
    defer folder.close(io);
    var entries = folder.iterate();
    const first = entries.next(io) catch |err| return if (err == error.Canceled) error.Canceled else false;
    return first == null;
}

const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    question: Question = .{ .game = &stand_in.game, .data = null, .unfinished = &.{}, .room = null },

    fn init() Fixture {
        return .{ .memory = .init(testing.allocator), .tmp = testing.tmpDir(.{ .iterate = true }) };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        const arena = fixture.memory.allocator();
        return std.fs.path.join(arena, &.{ try fixture.tmp.dir.realPathFileAlloc(testing.io, ".", arena), name });
    }

    fn makeFile(fixture: *Fixture, folder: []const u8, name: []const u8) !void {
        try fixture.tmp.dir.createDirPath(testing.io, folder);
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(fixture.memory.allocator(), &.{ folder, name }), .data = "made up" });
    }

    fn look(fixture: *Fixture, name: []const u8) !Found {
        return module.look(fixture.memory.allocator(), testing.io, fixture.question, try fixture.path(name));
    }

    fn prepare(fixture: *Fixture, name: []const u8) !Ready {
        return module.prepare(fixture.memory.allocator(), testing.io, fixture.question, try fixture.path(name));
    }

    fn propose(fixture: *Fixture) ![]const u8 {
        const folder = try module.propose(fixture.memory.allocator(), testing.io, fixture.question, try fixture.path("games"));
        return std.fs.path.basename(folder);
    }
};
const module = @This();

test "a folder says what is there already" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    try testing.expect(try fixture.look("new/deep") == .free);
    try fixture.tmp.dir.createDir(testing.io, "empty", .default_dir);
    try testing.expect(try fixture.look("empty") == .free);
    try fixture.makeFile("other", "notes.txt");
    try testing.expect(try fixture.look("other") == .filled);
    try fixture.makeFile("game", "game.dat");
    try testing.expect(try fixture.look("game") == .game);
    try testing.expect((try fixture.look("other/notes.txt")).unwritable == error.NotDir);
    // An install that stopped may have left what looks like the game.
    fixture.question.unfinished = &.{try fixture.path("game")};
    try testing.expect(try fixture.look("game") == .unfinished);
}

test "the disk needs the room, with a margin" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    fixture.question.room = std.math.maxInt(u64) / 2;
    const room = (try fixture.look("new/deep")).no_room;
    try testing.expect(room.free > 0 and room.free < room.needed);
    try testing.expect(try fixture.prepare("new/deep") == .refused);
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "new", .{}));
    fixture.question.room = 1;
    try testing.expect(try fixture.look("new/deep") == .free);
}

test "a folder in the launcher's own data is refused, and nothing is made there" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    fixture.question.data = .{ .path = try fixture.path("data") };
    try fixture.tmp.dir.createDirPath(testing.io, "data/engines");
    try stand_in.linkFolder(testing.io, try fixture.path("data/engines"), try fixture.path("link"));
    for ([_][]const u8{ "data/engines/one/1.1.0", "link/one" }) |name| {
        // Even for an install that didn't end there.
        fixture.question.unfinished = &.{try fixture.path(name)};
        try testing.expect((try fixture.prepare(name)).refused == .reserved);
    }
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "data/engines/one", .{}));
    try testing.expect((try fixture.prepare("data/games/one")).ready.made);
}

test "only a folder that wasn't there is one the launcher made" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    try testing.expect((try fixture.prepare("new/deep")).ready.made);
    try testing.expect(!(try fixture.prepare("new/deep")).ready.made);
    try fixture.makeFile("game", "game.dat");
    try testing.expect((try fixture.prepare("game")).refused == .game);
}

test "a folder that can't be written to is refused, and nothing is left" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    try fixture.tmp.dir.createDir(testing.io, "closed", .default_dir);
    const closed = try fixture.path("closed");
    defer _ = stand_in.setWritable(testing.io, closed, true) catch {};
    if (!try stand_in.setWritable(testing.io, closed, false)) return error.SkipZigTest;
    for ([_][]const u8{ "closed", "closed/new" }) |name| {
        const why = (try fixture.prepare(name)).refused.unwritable;
        try testing.expect(why == error.AccessDenied or why == error.PermissionDenied);
    }
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "closed/new", .{}));
}

test "the folder proposed is a free one, or the one of an install that didn't end" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    try testing.expectEqualStrings("Stand-in", try fixture.propose());
    try fixture.makeFile("games/Stand-in", "game.dat");
    try testing.expectEqualStrings("Stand-in 2", try fixture.propose());
    fixture.question.unfinished = &.{try fixture.path("games/Stand-in")};
    try testing.expectEqualStrings("Stand-in", try fixture.propose());
}
