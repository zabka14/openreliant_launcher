//! The engines the launcher keeps in its own folder: `engines/<engine>/<version>/`, with all that
//! came in the engine's archive. An archive is added the same way wherever it comes from, a download
//! or a file of the player's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const archives = @import("archive.zig");
const disk = @import("disk.zig");
const DataFolder = @import("data_folder.zig").DataFolder;
const engines = @import("engines.zig");
const Engine = engines.Engine;
const releases = @import("releases.zig");
const Target = releases.Target;
const stand_in = @import("stand_in.zig");
const stand_in_archive = @import("stand_in_archive.zig");

/// Far more than an engine takes on the disk.
const limits: archives.Limits = .{ .bytes = 1024 * 1024 * 1024 };

/// Held for the short moments when two jobs that use the store would be in each other's way.
var lock: Io.Mutex = .init;

pub const Store = struct {
    /// The folder of the engines.
    engines: []const u8,
    /// Where archives are fetched and unpacked, on the same disk so that an engine can be moved.
    downloads: []const u8,

    pub fn in(folder: DataFolder, arena: Allocator) Allocator.Error!Store {
        return .{ .engines = try folder.join(arena, .engines), .downloads = try folder.join(arena, .downloads) };
    }
};

pub const Added = struct {
    /// The full path of the engine's program.
    program: []const u8,
    /// As the program gave it.
    version: engines.Version,
};

/// Why an archive isn't added. The store is then as it was.
pub const Refusal = union(enum) {
    /// It doesn't hold one folder of the engine, with its program.
    not_engine,
    damaged,
    /// It is for this other system.
    other_target: Target,
    too_old: engines.Version,
    /// Its program can't be run here.
    unstartable: anyerror,
    /// The folder of this version is there already, with this file or folder in it that isn't the
    /// engine's.
    holds: []const u8,
};

pub const Outcome = union(enum) {
    added: Added,
    refused: Refusal,
};

/// Unpacks the archive in `file` apart, checks that it is `engine` for `target`, asks its program
/// for its version, and only then moves it to the store. A folder that is there for that version is
/// replaced, unless it holds something that isn't in the archive. What it returns is in `arena`.
pub fn add(arena: Allocator, io: Io, store: Store, engine: *const Engine, target: Target, file: Io.File) !Outcome {
    var work: Workspace = try .open(arena, io, store);
    defer work.delete(io);
    var unpacked = try work.dir.createDirPathOpen(io, "unpacked", .{ .open_options = .{ .iterate = true } });
    defer unpacked.close(io);
    archives.unpack(io, file, unpacked, limits) catch |err| return switch (err) {
        error.NotAnArchive, error.UnsafeArchive, error.ArchiveTooLarge => .{ .refused = .not_engine },
        error.DamagedArchive => .{ .refused = .damaged },
        else => |other| other,
    };

    const top = try onlyFolder(arena, io, unpacked) orelse return .{ .refused = .not_engine };
    const name = releases.Name.parse(engine, top) orelse return .{ .refused = .not_engine };
    if (!std.meta.eql(name.target, target)) return .{ .refused = .{ .other_target = name.target } };
    if (!engine.supports(name.version)) return .{ .refused = .{ .too_old = name.version } };

    const program_file = try target.programFile(arena, engine.program);
    const folder = try std.fs.path.join(arena, &.{ work.path, "unpacked", top });
    const program = try std.fs.path.join(arena, &.{ folder, program_file });
    // A `.zip` doesn't say what can be run.
    if (Io.File.Permissions.has_executable_bit) Io.Dir.cwd().setFilePermissions(io, program, .executable_file, .{}) catch |err| switch (err) {
        error.FileNotFound => return .{ .refused = .not_engine },
        else => |other| return other,
    };
    switch (try engines.ask(arena, io, engine, program)) {
        .version => |version| if (version.order(name.version) != .eq) return .{ .refused = .not_engine },
        .too_old => |version| return .{ .refused = .{ .too_old = version } },
        .stranger => return .{ .refused = .not_engine },
        .unstartable => |err| return .{ .refused = if (err == error.FileNotFound) .not_engine else .{ .unstartable = err } },
    }

    const version = try std.fmt.allocPrint(arena, "{f}", .{name.version});
    const shelf = try std.fs.path.join(arena, &.{ store.engines, engine.id });
    try Io.Dir.cwd().createDirPath(io, shelf);
    const place = try std.fs.path.join(arena, &.{ shelf, version });
    if (try replace(arena, io, folder, place, try std.fs.path.join(arena, &.{ work.path, "replaced" }))) |other| return .{ .refused = .{ .holds = other } };
    const real = try Io.Dir.cwd().realPathFileAlloc(io, place, arena);
    return .{ .added = .{ .program = try std.fs.path.join(arena, &.{ real, program_file }), .version = name.version } };
}

/// The name of the one folder that `dir` holds, or null when it holds anything else.
fn onlyFolder(arena: Allocator, io: Io, dir: Io.Dir) !?[]const u8 {
    var entries = dir.iterate();
    const first = try entries.next(io) orelse return null;
    if (first.kind != .directory) return null;
    const name = try arena.dupe(u8, first.name);
    return if (try entries.next(io) == null) name else null;
}

/// Moves the folder `from` to `place`. One that is there goes to `aside`, and comes back when `from`
/// can't take its place. When it holds something that `from` doesn't, nothing is moved, and the path of
/// that is returned: what is moved aside is deleted later.
fn replace(arena: Allocator, io: Io, from: []const u8, place: []const u8, aside: []const u8) !?[]const u8 {
    try lock.lock(io);
    defer lock.unlock(io);
    if (try firstOther(arena, io, from, place)) |other| return other;
    const had = if (disk.move(io, place, aside)) |_| true else |err| switch (err) {
        error.FileNotFound => false,
        else => return err,
    };
    disk.move(io, from, place) catch |err| {
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        if (had) disk.move(io, aside, place) catch {};
        return err;
    };
    return null;
}

/// The path of the first file or folder in the folder `place` that `from` doesn't have too, or `place`
/// itself when it isn't a folder. Null when there is none, or nothing at `place`.
fn firstOther(arena: Allocator, io: Io, from: []const u8, place: []const u8) !?[]const u8 {
    const cwd = Io.Dir.cwd();
    const stat = cwd.statFile(io, place, .{ .follow_symlinks = false }) catch |err| return switch (err) {
        error.FileNotFound => null,
        else => err,
    };
    if (stat.kind != .directory) return place;
    var old = try cwd.openDir(io, place, .{ .iterate = true, .follow_symlinks = false });
    defer old.close(io);
    const new = try cwd.openDir(io, from, .{});
    defer new.close(io);
    var walker = try old.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        const kind = (try old.statFile(io, entry.path, .{ .follow_symlinks = false })).kind;
        // An archive holds no links, so one is never the engine's.
        if (new.statFile(io, entry.path, .{ .follow_symlinks = false })) |same| {
            if (same.kind == kind) continue;
        } else |err| if (err != error.FileNotFound) return err;
        return try std.fs.path.join(arena, &.{ place, entry.path });
    }
    return null;
}

/// A folder for work that isn't finished, in the store's folder of downloads. Several can be there at
/// once. What a launcher left there when it was stopped is deleted by `clear`.
pub const Workspace = struct {
    path: []const u8,
    dir: Io.Dir,
    parent: []const u8,

    /// The start of the names of these folders. The folder of downloads may hold others.
    const prefix = "engine-";

    /// What follows in the names of the ones this run of the launcher makes: a random number, made
    /// with the first of them.
    var run: std.atomic.Value(u32) = .init(0);

    fn runNumber(io: Io) u32 {
        var made: [4]u8 = undefined;
        io.random(&made);
        // Zero stands for none yet.
        const number = @max(1, std.mem.readInt(u32, &made, .little));
        return run.cmpxchgStrong(0, number, .monotonic, .monotonic) orelse number;
    }

    pub fn open(arena: Allocator, io: Io, store: Store) !Workspace {
        var random: [8]u8 = undefined;
        io.random(&random);
        const name = try std.fmt.allocPrint(arena, "{s}{x:0>8}-{x}", .{ prefix, runNumber(io), &random });
        const path = try std.fs.path.join(arena, &.{ store.downloads, name });
        // Another job may be deleting the folder of downloads, which it left empty.
        try lock.lock(io);
        defer lock.unlock(io);
        return .{ .path = path, .dir = try Io.Dir.cwd().createDirPathOpen(io, path, .{}), .parent = store.downloads };
    }

    /// Deletes the folder and all it holds, even from a job that is cancelled.
    pub fn delete(work: *Workspace, io: Io) void {
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        work.dir.close(io);
        // What stays, such as a file an antivirus holds, goes with the next `clear`.
        Io.Dir.cwd().deleteTree(io, work.path) catch {};
        // The folder of downloads too, when nothing else is in it.
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        Io.Dir.cwd().deleteDir(io, work.parent) catch {};
    }

    /// Deletes the folders left by an earlier launcher, and leaves alone those of work that goes on.
    pub fn clear(io: Io, store: Store) Io.Cancelable!void {
        var downloads = Io.Dir.cwd().openDir(io, store.downloads, .{ .iterate = true }) catch |err| return switch (err) {
            error.Canceled => |canceled| canceled,
            else => {},
        };
        defer downloads.close(io);
        var buffer: [prefix.len + 8]u8 = undefined;
        const own = std.fmt.bufPrint(&buffer, "{s}{x:0>8}", .{ prefix, runNumber(io) }) catch unreachable;
        var entries = downloads.iterate();
        while (entries.next(io) catch |err| return switch (err) {
            error.Canceled => |canceled| canceled,
            else => {},
        }) |entry| {
            if (!std.mem.startsWith(u8, entry.name, prefix) or std.mem.startsWith(u8, entry.name, own)) continue;
            downloads.deleteTree(io, entry.name) catch |err| switch (err) {
                error.Canceled => |canceled| return canceled,
                else => {},
            };
        }
    }
};

const testing = std.testing;

/// A store in a temporary folder.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    store: Store,

    fn create() !Fixture {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        // A full path, as the program gives: an engine is started from its own folder.
        const root = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        const folder: DataFolder = .{ .path = try std.fs.path.join(memory.allocator(), &.{ root, "data" }) };
        const store: Store = try .in(folder, memory.allocator());
        return .{ .memory = memory, .tmp = tmp, .store = store };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn addBytes(fixture: *Fixture, bytes: []const u8) !Outcome {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "given", .data = bytes });
        const file = try fixture.tmp.dir.openFile(testing.io, "given", .{});
        defer file.close(testing.io);
        return add(fixture.memory.allocator(), testing.io, fixture.store, &stand_in.engine, .host, file);
    }

    fn addEngine(fixture: *Fixture, engine: stand_in_archive.EngineArchive) !Outcome {
        return fixture.addBytes(try stand_in_archive.makeEngine(fixture.memory.allocator(), engine));
    }

    /// The versions in the store, and nothing half done beside them.
    fn expectVersions(fixture: *Fixture, versions: []const []const u8) !void {
        try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "data/downloads", .{}));
        var shelf = fixture.tmp.dir.openDir(testing.io, "data/engines/stand-in-engine", .{ .iterate = true }) catch |err| {
            try testing.expectEqual(error.FileNotFound, err);
            return testing.expectEqual(0, versions.len);
        };
        defer shelf.close(testing.io);
        var count: usize = 0;
        var entries = shelf.iterate();
        while (try entries.next(testing.io)) |entry| : (count += 1) {
            for (versions) |version| {
                if (std.mem.eql(u8, version, entry.name)) break;
            } else return error.TestUnexpectedResult;
        }
        try testing.expectEqual(versions.len, count);
    }
};

test "an archive becomes an engine in a folder of its version, with all it holds" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    for (std.enums.values(archives.Kind)) |kind| {
        const version = if (kind == .zip) "1.1.0-rc.9" else "1.1.0";
        const added = (try fixture.addEngine(.{ .version = version, .kind = kind })).added;
        try testing.expectFmt(version, "{f}", .{added.version});
        try testing.expect(std.fs.path.isAbsolute(added.program));
        // It runs from there, with what came beside it.
        const answer = try engines.ask(arena, testing.io, &stand_in.engine, added.program);
        try testing.expect(answer.version.order(added.version) == .eq);
        const tool = try std.fs.path.join(arena, &.{ std.fs.path.dirname(added.program).?, "tool.txt" });
        try Io.Dir.cwd().access(testing.io, tool, .{});
    }
    try fixture.expectVersions(&.{ "1.1.0-rc.9", "1.1.0" });
}

test "a version that is there already is replaced" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const first = (try fixture.addEngine(.{})).added;
    // It lacks a file, and another one was changed.
    const folder = std.fs.path.dirname(first.program).?;
    const tool = try std.fs.path.join(fixture.memory.allocator(), &.{ folder, "tool.txt" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = tool, .data = "changed" });
    try Io.Dir.cwd().deleteFile(testing.io, first.program);
    const second = (try fixture.addEngine(.{})).added;
    try testing.expectEqualStrings(first.program, second.program);
    try Io.Dir.cwd().access(testing.io, first.program, .{});
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, tool, fixture.memory.allocator(), .unlimited);
    try testing.expect(!std.mem.eql(u8, "changed", text));
    try fixture.expectVersions(&.{"1.1.0"});
}

test "a version whose folder holds something else is left as it is" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const io = testing.io;
    const dir = fixture.tmp.dir;
    const shelf = "data/engines/stand-in-engine/";
    try dir.createDirPath(io, "mine");
    try dir.writeFile(io, .{ .sub_path = "mine/save", .data = "progress" });
    const Other = enum { file, folder, deep, link, only, file_in_place, link_in_place };
    for (std.enums.values(Other), 0..) |other, minor| {
        const version = try std.fmt.allocPrint(arena, "1.{d}.0", .{minor + 1});
        const place = try std.mem.concat(arena, u8, &.{ shelf, version });
        switch (other) {
            .file, .folder, .deep, .link => _ = (try fixture.addEngine(.{ .version = version })).added,
            .only => try dir.createDirPath(io, place),
            .file_in_place, .link_in_place => {},
        }
        const inside = switch (other) {
            .file, .only => "save",
            .folder => "saves",
            // The engine has a file of that name.
            .deep => "tool.txt",
            .link => "mods",
            .file_in_place, .link_in_place => "",
        };
        const path = if (inside.len > 0) try std.fs.path.join(arena, &.{ place, inside }) else place;
        const root = try dir.realPathFileAlloc(io, ".", arena);
        const full = try std.fs.path.resolve(arena, &.{ root, path });
        switch (other) {
            .file, .only, .file_in_place => try dir.writeFile(io, .{ .sub_path = path, .data = "progress" }),
            .folder => try dir.createDir(io, path, .default_dir),
            .deep => {
                try dir.deleteFile(io, path);
                try dir.createDirPath(io, try std.mem.concat(arena, u8, &.{ path, "/deep" }));
            },
            .link, .link_in_place => try stand_in.linkFolder(io, try std.fs.path.join(arena, &.{ root, "mine" }), full),
        }
        const refused = (try fixture.addEngine(.{ .version = version })).refused;
        try testing.expectEqualStrings(full, try std.fs.path.resolve(arena, &.{refused.holds}));
        try dir.access(io, path, .{});
    }
    try dir.access(io, "mine/save", .{});
    try testing.expectError(error.FileNotFound, dir.access(io, "data/downloads", .{}));
}

test "an archive that isn't the engine for this system is refused, and the store stays as it was" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    _ = try fixture.addEngine(.{});
    const arena = fixture.memory.allocator();
    const make = stand_in_archive.make;
    const top = try std.fmt.allocPrint(arena, "engine-v1.2.0-{f}/", .{Target.host});
    const inside = try std.mem.concat(arena, u8, &.{ top, "notes.txt" });

    for ([_][]const u8{
        "not an archive",
        try make(arena, .zip, &.{}),
        // Without the program.
        try make(arena, .zip, &.{ .{ .name = top }, .{ .name = inside } }),
        // With something beside the folder.
        try make(arena, .tar_gz, &.{ .{ .name = inside }, .{ .name = "more.txt" } }),
        try make(arena, .zip, &.{.{ .name = "mod/notes.txt" }}),
        try make(arena, .zip, &.{.{ .name = "../notes.txt" }}),
    }) |bytes| try testing.expectEqual(Refusal.not_engine, (try fixture.addBytes(bytes)).refused);

    const whole = try stand_in_archive.makeEngine(arena, .{ .version = "1.2.0" });
    try testing.expectEqual(Refusal.damaged, (try fixture.addBytes(whole[0 .. whole.len - 30])).refused);

    const other: Target = .{ .os = Target.host.os, .arch = if (Target.host.arch == .x86_64) .aarch64 else .x86_64 };
    try testing.expectEqual(other, (try fixture.addEngine(.{ .version = "1.2.0", .target = other })).refused.other_target);
    try testing.expectFmt("1.0.2", "{f}", .{(try fixture.addEngine(.{ .version = "1.0.2" })).refused.too_old});
    // A program that says something else than its folder.
    try testing.expectEqual(Refusal.not_engine, (try fixture.addEngine(.{ .version = "1.2.0", .answer = "engine 1.1.0\n" })).refused);
    try testing.expectEqual(Refusal.not_engine, (try fixture.addEngine(.{ .version = "1.2.0", .answer = "something\n" })).refused);
    try fixture.expectVersions(&.{"1.1.0"});
}

test "what stopped work left is deleted, and nothing else" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    for ([_][]const u8{ "data/downloads/engine-01/unpacked", "data/downloads/mod-01" }) |path| try fixture.tmp.dir.createDirPath(testing.io, path);
    const arena = fixture.memory.allocator();
    var working: Workspace = try .open(arena, testing.io, fixture.store);
    defer working.delete(testing.io);
    try Workspace.clear(testing.io, fixture.store);
    try Io.Dir.cwd().access(testing.io, working.path, .{});
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "data/downloads/engine-01", .{}));
    try fixture.tmp.dir.access(testing.io, "data/downloads/mod-01", .{});
}
