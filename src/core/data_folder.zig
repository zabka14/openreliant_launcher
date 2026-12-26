//! The folder the launcher keeps its own files in: the one the system gives each user, or the one
//! `--data-dir` names. Never the folder of its program, which may not be writable.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const disk = @import("disk.zig");
const paths = @import("paths.zig");
const stand_in = @import("stand_in.zig");

/// What the folder holds. Each is made by the part of the launcher that first needs it.
pub const Entry = enum {
    /// The launcher's settings, and the list of installations.
    settings,
    /// The launcher's own log.
    log,
    /// Held by the launcher while it runs, so that only one does (`instance.zig`).
    lock,
    /// Made by another start of the launcher, to ask the one that runs for its window.
    call,
    /// Held by the game while it runs (`launch.zig`).
    running,
    /// The engines, one folder for each version.
    engines,
    /// Downloads that aren't whole yet.
    downloads,
    /// What can be fetched or read again: catalogues, thumbnails, a disc's pictures.
    cache,
    /// The logs of installs, and those kept after a crash.
    logs,
    /// The games installed where the launcher proposes.
    games,

    pub fn name(entry: Entry) []const u8 {
        return switch (entry) {
            .settings => "launcher.ini",
            .log => "launcher.log",
            .lock => "launcher.lock",
            .call => "launcher.call",
            .running => "game.running",
            .engines, .downloads, .cache, .logs, .games => @tagName(entry),
        };
    }
};

pub const DataFolder = struct {
    path: []const u8,

    /// Where `entry` is.
    pub fn join(folder: DataFolder, arena: Allocator, entry: Entry) Allocator.Error![]const u8 {
        return std.fs.path.join(arena, &.{ folder.path, entry.name() });
    }

    /// Whether `path`, a full path where nothing may be yet, is in this folder and not in its games. A
    /// game there could go with the launcher's own files, such as an engine that is replaced. This is
    /// the one place that tells whether a game may be put in a folder.
    ///
    /// The places are compared once their links are followed, by their paths and by what the system
    /// tells them apart by, since a folder can be reached in more ways than one.
    pub fn reserves(folder: DataFolder, arena: Allocator, io: Io, path: []const u8) !bool {
        // Any of these can be a link that leads out of the data folder.
        const own = [_]Entry{ .engines, .downloads, .cache, .logs };
        var reserved: [own.len]Place = undefined;
        for (&reserved, own) |*place, entry| place.* = try .find(arena, io, try folder.join(arena, entry));
        const games: Place = try .find(arena, io, try folder.join(arena, .games));
        const whole: Place = try .find(arena, io, folder.path);

        // The first of them on the way up is the one that `path` is in.
        var at = (try Place.find(arena, io, path)).path;
        while (true) {
            const place: Place = .{ .path = at, .identity = try Place.identify(io, at) };
            for (reserved) |other| if (try place.is(arena, other)) return true;
            if (try place.is(arena, games)) return false;
            if (try place.is(arena, whole)) return true;
            at = std.fs.path.dirname(at) orelse return false;
        }
    }
};

/// A folder, wherever its path leads.
const Place = struct {
    /// With no link in it.
    path: []const u8,
    /// Null when it isn't there, or when the system doesn't tell.
    identity: ?disk.Identity,

    fn find(arena: Allocator, io: Io, given: []const u8) !Place {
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

    fn identify(io: Io, path: []const u8) Io.Cancelable!?disk.Identity {
        const opened = Io.Dir.cwd().openDir(io, path, .{}) catch |err| return if (err == error.Canceled) error.Canceled else null;
        defer opened.close(io);
        return disk.identify(opened) catch null;
    }

    fn is(place: Place, arena: Allocator, other: Place) Allocator.Error!bool {
        if (try paths.same(arena, place.path, other.path)) return true;
        return std.meta.eql(place.identity orelse return false, other.identity orelse return false);
    }
};

test DataFolder {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const sep = std.fs.path.sep_str;
    // The system's folder ends with a separator, the one a person gives may not.
    for ([_][]const u8{ "data", "data" ++ sep }) |path| {
        const folder: DataFolder = .{ .path = path };
        try testing.expectEqualStrings("data" ++ sep ++ "launcher.ini", try folder.join(arena.allocator(), .settings));
        try testing.expectEqualStrings("data" ++ sep ++ "engines", try folder.join(arena.allocator(), .engines));
    }
}

/// A data folder in `data`, with folders of the player's beside it.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    root: []const u8,

    fn create() !Fixture {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const root = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        try tmp.dir.createDirPath(testing.io, "mine");
        return .{ .memory = memory, .tmp = tmp, .root = root };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    /// Not resolved: each path is as the test writes it.
    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        return std.mem.concat(fixture.memory.allocator(), u8, &.{ fixture.root, std.fs.path.sep_str, name });
    }

    fn link(fixture: *Fixture, target: []const u8, name: []const u8) !void {
        try stand_in.linkFolder(testing.io, try fixture.path(target), try fixture.path(name));
    }

    fn expect(fixture: *Fixture, expected: bool, name: []const u8) !void {
        try fixture.expectFull(expected, try fixture.path(name));
    }

    fn expectFull(fixture: *Fixture, expected: bool, full: []const u8) !void {
        const folder: DataFolder = .{ .path = try fixture.path("data") };
        errdefer std.debug.print("{s}\n", .{full});
        try testing.expectEqual(expected, try folder.reserves(fixture.memory.allocator(), testing.io, full));
    }
};

test "the launcher's own data is reserved, but for its games" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // Before anything is there, and after.
    for (0..2) |_| {
        for ([_][]const u8{
            "data",                       "data/",               "data/engines",
            "data/engines/one/1.1.0",     "data/engines/new/er", "data/downloads/one",
            "data/games/../engines/one",  "data/new",            "data/games 2",
            "mine/../data/engines/1.1.0", "data/./cache",        "data/launcher.ini/new",
        }) |name| try fixture.expect(true, name);
        for ([_][]const u8{ "", "mine", "mine/new/er", "data 2", "data/games", "data/games/one", "data/engines/../games/one", "data/../mine" }) |name|
            try fixture.expect(false, name);
        try fixture.tmp.dir.createDirPath(testing.io, "data/engines/one/1.1.0");
        try fixture.tmp.dir.createDirPath(testing.io, "data/games/one");
        try fixture.tmp.dir.createDirPath(testing.io, "data/downloads");
    }
}

test "a link into the launcher's own data doesn't hide it" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.tmp.dir.createDirPath(testing.io, "data/engines/one/1.1.0");
    try fixture.tmp.dir.createDirPath(testing.io, "data/games/one");
    try fixture.link("data/engines", "mine/engines");
    try fixture.link("data", "mine/data");
    try fixture.link("data/engines/one", "data/games/two");
    try fixture.link("mine", "again");
    for ([_][]const u8{ "mine/engines", "mine/engines/new/er", "mine/data/engines/one", "mine/data/new", "data/games/two/1.2.0", "again/engines/one" }) |name|
        try fixture.expect(true, name);
    for ([_][]const u8{ "mine/data/games/three", "again/new" }) |name| try fixture.expect(false, name);
}

test "the launcher's own folders can be links themselves" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.tmp.dir.createDirPath(testing.io, "data");
    try fixture.tmp.dir.createDirPath(testing.io, "mine/library/engines");
    try fixture.link("mine/library", "data/games");
    try fixture.link("mine/library/engines", "data/engines");
    try fixture.expect(true, "mine/library/engines/one");
    try fixture.expect(true, "data/games/engines/one");
    try fixture.expect(true, "data/new");
    try fixture.expect(false, "mine/library/one");
    try fixture.expect(false, "data/games/one");
}

test "the other ways Windows writes a path don't hide the launcher's own data" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    try fixture.tmp.dir.createDirPath(testing.io, "data/engines/one");
    try fixture.tmp.dir.createDirPath(testing.io, "data/games");
    for ([_][]const u8{ "DATA\\Engines\\ONE", "data\\engines.\\one", "data/engines /new" }) |name| try fixture.expect(true, name);
    try fixture.expect(false, "DATA\\Games\\one");
    const engines = try std.fs.path.resolve(arena, &.{try fixture.path("data/engines")});
    const games = try std.fs.path.resolve(arena, &.{try fixture.path("data/games")});
    // As a share of this computer, which only some users can open.
    const share = "\\\\localhost\\{c}$\\{s}";
    for ([_][]const u8{ "\\\\?\\{c}:\\{s}", "\\\\.\\{c}:\\{s}", share }) |form| {
        inline for (.{ engines, games }, .{ true, false }) |place, expected| {
            const start = std.mem.replaceOwned(u8, arena, form, "{c}", place[0..1]) catch return error.OutOfMemory;
            const full = try std.mem.replaceOwned(u8, arena, start, "{s}", place[3..]);
            const there = if (Io.Dir.cwd().access(testing.io, full, .{})) |_| true else |_| false;
            if (there) try fixture.expectFull(expected, full) else try testing.expect(form.ptr == share.ptr);
        }
    }
}
