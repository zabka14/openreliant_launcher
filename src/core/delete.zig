//! Deleting a folder with all it holds: the one place where the launcher does so for a folder that
//! isn't its own data. It takes no bare path. It takes an installation, whose entry says whether the
//! launcher made the folder, or a copy that the settings say isn't whole. As it starts, it looks again
//! at what the folder is, and refuses when it isn't sure. The folder of an installation says that it
//! isn't whole (`mark.zig`) from before its first file goes until the last one has.
//!
//! A link in the folder is deleted, and never followed.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const contract = @import("game.zig");
const copy = @import("copy.zig");
const disk = @import("disk.zig");
const Game = contract.Game;
const Job = @import("job.zig").Job;
const Installation = @import("library.zig").Installation;
const mark = @import("mark.zig");
const paths = @import("paths.zig");
const stage = @import("stage.zig");
const stand_in = @import("stand_in.zig");

pub const What = union(enum) {
    installation: Installation,
    /// The folder of a copy that isn't whole, as the settings name it (`leftovers.zig`).
    copy: []const u8,

    fn folder(what: What) []const u8 {
        return switch (what) {
            .installation => |installation| installation.folder,
            .copy => |path| path,
        };
    }
};

pub const Order = struct {
    what: What,
    /// Full paths of files and folders that must stay: a folder that is one of them, or that holds
    /// one, isn't deleted.
    kept: []const []const u8,
};

pub const Event = union(enum) {
    /// A question: the folder can be deleted. Nothing is until the answer is true.
    ready,
    done,
    /// Nothing was deleted.
    refused: Refusal,
    /// It stopped at the file or folder `path`. The error is `Canceled` when it was cancelled.
    stopped: struct {
        path: []const u8,
        err: anyerror,
        /// Whether anything was deleted before.
        touched: bool,
    },
};

/// Why a folder isn't one to delete.
pub const Refusal = union(enum) {
    /// The entry doesn't say that the launcher made it.
    not_made,
    /// It isn't the folder that the launcher made, but another one at the same path.
    another,
    /// It is the root of a disk.
    root,
    /// It is a link to another folder, which the launcher may not have made.
    link,
    /// This place, which has to stay, is in it, or is the folder itself.
    keeps: []const u8,
    /// It isn't there, and the folder it was in is.
    gone,
    /// It holds something else than what the launcher put there.
    other,
    /// It holds files of the game that couldn't be put back in its folder, for this reason.
    holds_game: anyerror,
    unreadable: anyerror,
};

pub const Delete = Job(Event, bool);

/// The job's work. What `order` points at must live as long as the job.
pub fn run(job: *Delete, order: Order) Io.Cancelable!void {
    var work: Work = .{ .job = job, .arena = job.arena(), .io = job.io, .at = order.what.folder() };
    work.delete(order) catch |err| {
        // Even a cancelled one tells whether it left the folder whole.
        job.sendLast(.{ .stopped = .{ .path = work.at, .err = err, .touched = work.touched } });
    };
}

/// Deletes the folder `name` of `parent`, which is the launcher's own, with all it holds, by the same
/// rules. `path` is its full path.
pub fn deleteOwn(arena: Allocator, io: Io, parent: Io.Dir, name: []const u8, path: []const u8) !void {
    var work: Work = .{ .job = null, .arena = arena, .io = io, .at = path };
    try work.deleteFolder(parent, name, path, null);
}

/// How often what another program holds is tried again on Windows, where an antivirus may look at a
/// file for a moment.
const tries_max = 8;
const try_wait: Io.Duration = .fromMilliseconds(250);

const Work = struct {
    /// What asks for it to stop, if anything does.
    job: ?*Delete,
    arena: Allocator,
    io: Io,
    /// What it is working on, for `Event.stopped`.
    at: []const u8,
    touched: bool = false,

    /// The folder to delete: its name in the folder it is in, which is open.
    const Place = struct { parent: Io.Dir, name: []const u8 };

    fn delete(work: *Work, order: Order) !void {
        const job = work.job.?;
        const place = switch (try work.look(order)) {
            .place => |place| place,
            .refused => |why| return job.send(.{ .refused = why }),
        };
        defer place.parent.close(job.io);
        if (!try job.ask(.ready)) return;
        switch (order.what) {
            .installation => |installation| try work.deleteGame(place, installation.folder),
            .copy => |path| {
                if (try stage.isStage(job.io, place.parent, place.name)) stage.putBack(work.arena, job.io, path) catch |err| switch (err) {
                    error.Canceled => return err,
                    else => return job.send(.{ .refused = .{ .holds_game = err } }),
                };
                try work.deleteFolder(place.parent, place.name, path, null);
            },
        }
        job.sendLast(.done);
    }

    /// Deletes a game's folder, which says that it isn't whole meanwhile. One that can't say so stays.
    fn deleteGame(work: *Work, place: Place, path: []const u8) !void {
        const marked = marked: {
            const folder = try place.parent.openDir(work.io, place.name, .{ .follow_symlinks = false });
            defer folder.close(work.io);
            break :marked try mark.put(work.io, folder);
        };
        errdefer if (marked and !work.touched) work.unmark(place);
        try work.deleteFolder(place.parent, place.name, path, mark.name);
    }

    /// Takes the mark off a folder that lost nothing, even once cancelled.
    fn unmark(work: *Work, place: Place) void {
        const protection = work.io.swapCancelProtection(.blocked);
        defer _ = work.io.swapCancelProtection(protection);
        const folder = place.parent.openDir(work.io, place.name, .{ .follow_symlinks = false }) catch return;
        defer folder.close(work.io);
        mark.remove(work.io, folder) catch {};
    }

    const Looked = union(enum) { place: Place, refused: Refusal };

    /// Looks at what the folder is now.
    fn look(work: *Work, order: Order) !Looked {
        const arena = work.arena;
        const io = work.io;
        const cwd = Io.Dir.cwd();
        const written = order.what.folder();
        if (order.what == .installation and order.what.installation.made == null) return .{ .refused = .not_made };
        if (!std.fs.path.isAbsolute(written)) return .{ .refused = .{ .unreadable = error.BadPathName } };
        // Without a separator at its end, which would follow a link.
        const path = try std.fs.path.resolve(arena, &.{written});
        const above = std.fs.path.dirname(path) orelse return .{ .refused = .root };
        const name = std.fs.path.basename(path);

        const parent = cwd.openDir(io, above, .{}) catch |err| return refuse(err);
        var kept = false;
        defer if (!kept) parent.close(io);
        const stat = parent.statFile(io, name, .{ .follow_symlinks = false }) catch |err| return switch (err) {
            error.FileNotFound => .{ .refused = .gone },
            else => refuse(err),
        };
        switch (stat.kind) {
            .directory => {},
            .sym_link => return .{ .refused = .link },
            else => return .{ .refused = .{ .unreadable = error.NotDir } },
        }
        // The folder above may be reached through links, so the places are compared by their real
        // paths too.
        const real = parent.realPathFileAlloc(io, name, arena) catch |err| return refuse(err);
        if (std.fs.path.dirname(real) == null) return .{ .refused = .root };
        {
            const folder = parent.openDir(io, name, .{ .iterate = true, .follow_symlinks = false }) catch |err| return refuse(err);
            defer folder.close(io);
            if (disk.isMount(parent, folder) catch |err| return refuse(err)) return .{ .refused = .root };
            if (order.what == .installation) {
                // The player may have deleted that one, and put a folder of their own there.
                const there = disk.originOf(folder) orelse return .{ .refused = .another };
                if (!std.meta.eql(there, order.what.installation.made.?)) return .{ .refused = .another };
            }
        }
        for (order.kept) |place| {
            if (try paths.isIn(arena, place, path) or try paths.isIn(arena, place, real)) return .{ .refused = .{ .keeps = place } };
            const real_place = cwd.realPathFileAlloc(io, place, arena) catch |err| switch (err) {
                error.Canceled, error.OutOfMemory => return err,
                // One that isn't there, or is on a disk that is away, can't be in this folder.
                error.FileNotFound, error.NotDir, error.NoDevice, error.NetworkNotFound, error.BadPathName => continue,
                else => return refuse(err),
            };
            if (try paths.isIn(arena, real_place, real)) return .{ .refused = .{ .keeps = place } };
        }
        switch (order.what) {
            // What an install or a delete left can be any part of the game.
            .installation => |installation| if (!installation.incomplete) switch (try installation.game.inspect(arena, io, written, null)) {
                .installed => |folder| if (!try paths.same(arena, folder, written)) return .{ .refused = .other },
                .unreadable => |err| return refuse(err),
                else => return .{ .refused = .other },
            },
            .copy => if (!(copy.isUnfinished(io, parent, name) catch |err| return refuse(err))) return .{ .refused = .other },
        }
        kept = true;
        return .{ .place = .{ .parent = parent, .name = name } };
    }

    /// What can't be looked at isn't deleted.
    fn refuse(err: anyerror) error{ Canceled, OutOfMemory }!Looked {
        return switch (err) {
            error.Canceled => error.Canceled,
            error.OutOfMemory => error.OutOfMemory,
            else => .{ .refused = .{ .unreadable = err } },
        };
    }

    /// Deletes the folder `name` of `parent` and what it holds, its file `last` after all the others.
    /// `path` is its full path.
    fn deleteFolder(work: *Work, parent: Io.Dir, name: []const u8, path: []const u8, last: ?[]const u8) !void {
        const arena = work.arena;
        const io = work.io;
        var tries: usize = 1;
        while (true) : (tries += 1) {
            work.at = path;
            {
                // Closed before the folder is deleted.
                const folder = try parent.openDir(io, name, .{ .iterate = true, .follow_symlinks = false });
                defer folder.close(io);
                // Another disk, put in this folder.
                if (try disk.isMount(parent, folder)) return error.OtherDisk;
                var entries = folder.iterate();
                while (try entries.next(io)) |entry| {
                    if (last) |kept| if (std.mem.eql(u8, entry.name, kept)) continue;
                    const inside = try std.fs.path.join(arena, &.{ path, entry.name });
                    work.at = inside;
                    // Some disks don't tell what an entry is.
                    const kind = if (entry.kind == .unknown) (try folder.statFile(io, entry.name, .{ .follow_symlinks = false })).kind else entry.kind;
                    if (kind == .directory) {
                        try work.deleteFolder(folder, std.fs.path.basename(inside), inside, null);
                    } else try work.deleteOne(deleteFile, folder, entry.name);
                }
                if (last) |kept| {
                    work.at = try std.fs.path.join(arena, &.{ path, kept });
                    try work.deleteOne(deleteFile, folder, kept);
                }
            }
            work.at = path;
            work.deleteOne(Io.Dir.deleteDir, parent, name) catch |err| switch (err) {
                // Some disks leave entries out when others are deleted meanwhile, and Windows may keep
                // a deleted file until every program lets go of it.
                error.DirNotEmpty => {
                    if (tries == tries_max) return err;
                    try io.sleep(try_wait, .awake);
                    continue;
                },
                else => return err,
            };
            return;
        }
    }

    /// Deletes a file, or a link and not what it leads to.
    fn deleteFile(folder: Io.Dir, io: Io, name: []const u8) !void {
        folder.deleteFile(io, name) catch |err| switch (err) {
            // On Windows a link to a folder is deleted as a folder, which has to be empty: this can't
            // delete anything else.
            error.IsDir => try folder.deleteDir(io, name),
            else => return err,
        };
    }

    fn deleteOne(work: *Work, comptime call: anytype, folder: Io.Dir, name: []const u8) !void {
        var tries: usize = 1;
        while (true) : (tries += 1) {
            if (work.job) |job| try job.check();
            call(folder, work.io, name) catch |err| switch (err) {
                error.FileNotFound => return,
                error.AccessDenied, error.PermissionDenied, error.FileBusy => {
                    if (builtin.os.tag != .windows or tries == tries_max) return err;
                    try work.io.sleep(try_wait, .awake);
                    continue;
                },
                else => return err,
            };
            work.touched = true;
            return;
        }
    }
};

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    memory: std.heap.ArenaAllocator,
    root: []const u8,

    /// A folder with the game in `games/one`, and files of the player's beside it.
    fn create() !Fixture {
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        const root = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        try tmp.dir.createDirPath(testing.io, "games/one/saves/deep/er");
        try tmp.dir.createDirPath(testing.io, "mine/inside");
        for ([_][]const u8{ "games/one/game.dat", "games/one/saves/deep/er/save", "games/one/saves/save", "games/note", "mine/note", "mine/inside/note" }) |file|
            try tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = "kept" });
        return .{ .tmp = tmp, .memory = memory, .root = root };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        return std.fs.path.resolve(fixture.memory.allocator(), &.{ fixture.root, name });
    }

    /// An entry that says the launcher made the folder `name`, as it is now.
    fn made(fixture: *Fixture, name: []const u8) !Installation {
        const folder = try fixture.path(name);
        return .{ .id = "one", .game = &stand_in.game, .folder = folder, .name = "One", .made = try disk.originAt(testing.io, folder) orelse .{ .folder = 1, .born = 1 }, .engine = null };
    }

    const End = struct { asked: bool = false, last: ?Event = null };

    /// Runs the job, answers `answer` when it is ready to delete, and tells how it ended.
    fn run(fixture: *Fixture, order: Order, answer: bool) !End {
        const job: *Delete = try .create(testing.allocator, testing.io, null);
        defer job.destroy();
        try job.start(module.run, .{order});
        var end: End = .{};
        for (0..4000) |_| {
            while (job.next()) |event| {
                if (event == .ready) {
                    end.asked = true;
                    // Until the answer, everything is there.
                    try fixture.expectThere(&.{"games"});
                    job.answer(answer);
                    continue;
                }
                end.last = switch (event) {
                    .refused => |why| .{ .refused = switch (why) {
                        .keeps => |place| .{ .keeps = try fixture.memory.allocator().dupe(u8, place) },
                        else => why,
                    } },
                    .stopped => |stopped| .{ .stopped = .{ .path = try fixture.memory.allocator().dupe(u8, stopped.path), .err = stopped.err, .touched = stopped.touched } },
                    else => event,
                };
            }
            if (job.isOver()) return end;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    fn delete(fixture: *Fixture, what: What, kept: []const []const u8) !Event {
        const end = try fixture.run(.{ .what = what, .kept = kept }, true);
        const last = end.last orelse return error.TestExpectedEvent;
        if (last == .refused) try testing.expect(!end.asked);
        return last;
    }

    fn expectRefused(fixture: *Fixture, why: std.meta.Tag(Refusal), what: What, kept: []const []const u8) !void {
        try testing.expectEqual(why, std.meta.activeTag((try fixture.delete(what, kept)).refused));
        try fixture.expectThere(&all_files);
    }

    const all_files = [_][]const u8{ "games/one/game.dat", "games/one/saves/deep/er/save", "games/one/saves/save", "games/note", "mine/note", "mine/inside/note" };

    fn expectThere(fixture: *Fixture, names: []const []const u8) !void {
        for (names) |name| try fixture.tmp.dir.access(testing.io, name, .{});
    }

    fn expectGone(fixture: *Fixture, name: []const u8) !void {
        try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, name, .{ .follow_symlinks = false }));
    }
};
const module = @This();

test "a folder the launcher made is deleted with all it holds, and nothing beside it" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try testing.expectEqual(Event.done, try fixture.delete(.{ .installation = try fixture.made("games/one") }, &.{ try fixture.path("mine"), try fixture.path("games/one more"), try fixture.path("nowhere") }));
    try fixture.expectGone("games/one");
    try fixture.expectThere(&.{ "games/note", "mine/note", "mine/inside/note" });
    // It isn't there any more.
    try testing.expectEqual(Refusal.gone, (try fixture.delete(.{ .installation = try fixture.made("games/one") }, &.{})).refused);
}

test "nothing is deleted without the answer to the question" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const end = try fixture.run(.{ .what = .{ .installation = try fixture.made("games/one") }, .kept = &.{} }, false);
    try testing.expect(end.asked);
    try testing.expectEqual(null, end.last);
    try fixture.expectThere(&Fixture.all_files);
}

test "a folder the launcher didn't make is refused" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    for ([_]bool{ false, true }) |incomplete| {
        var adopted = try fixture.made("games/one");
        adopted.made = null;
        adopted.incomplete = incomplete;
        try fixture.expectRefused(.not_made, .{ .installation = adopted }, &.{});
    }
}

test "the root of a disk is refused" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // The answer to the question would be no, if there were one.
    const roots: []const []const u8 = if (builtin.os.tag == .windows) &.{ fixture.root[0..3], try std.mem.concat(fixture.memory.allocator(), u8, &.{ fixture.root[0..2], "/" }), "\\\\server\\share\\" } else if (builtin.os.tag == .linux) &.{ "/", "//", "/proc", "/proc/" } else &.{ "/", "//" };
    for (roots) |root| for ([_]bool{ false, true }) |incomplete| {
        var installation = try fixture.made("games/one");
        installation.folder = root;
        installation.incomplete = incomplete;
        const end = try fixture.run(.{ .what = .{ .installation = installation }, .kept = &.{} }, false);
        try testing.expect(!end.asked);
        try testing.expectEqual(Refusal.root, end.last.?.refused);
    };
}

test "a path that isn't whole is refused" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    for ([_][]const u8{ "", ".", "games/one", "C:games" }) |folder| {
        var installation = try fixture.made("games/one");
        installation.folder = folder;
        installation.incomplete = true;
        const end = try fixture.run(.{ .what = .{ .installation = installation }, .kept = &.{} }, false);
        try testing.expect(!end.asked);
        try testing.expect(end.last.?.refused == .unreadable);
    }
}

test "a folder that is or holds a place to keep is refused, however either is written" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const what: What = .{ .installation = try fixture.made("games/one") };
    try fixture.expectRefused(.keeps, what, &.{ try fixture.path("mine"), try fixture.path("games/one") });
    try fixture.expectRefused(.keeps, what, &.{try fixture.path("games/one/saves/deep")});
    try fixture.expectRefused(.keeps, what, &.{try fixture.path("games/one/game.dat")});
    // Even one that isn't there now, such as another installation on its way.
    try fixture.expectRefused(.keeps, what, &.{try fixture.path("games/one/later")});
    if (builtin.os.tag == .windows) {
        const upper = try std.ascii.allocUpperString(fixture.memory.allocator(), try fixture.path("games/one/saves"));
        try fixture.expectRefused(.keeps, what, &.{upper});
    }
    // Through a link, on either side.
    try stand_in.linkFolder(testing.io, try fixture.path("games"), try fixture.path("way"));
    try fixture.expectRefused(.keeps, what, &.{try fixture.path("way/one/saves")});
    try fixture.expectRefused(.keeps, .{ .installation = try fixture.made("way/one") }, &.{try fixture.path("games/one/saves")});
    // A folder reached through a link is still the one the launcher made.
    try testing.expectEqual(Event.done, try fixture.delete(.{ .installation = try fixture.made("way/one") }, &.{}));
    try fixture.expectGone("games/one");
    try fixture.expectThere(&.{ "games/note", "way" });
}

test "a link to a folder is refused, and one in the folder is deleted alone" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "mine/game.dat", .data = "" });
    try stand_in.linkFolder(testing.io, try fixture.path("mine"), try fixture.path("games/link"));
    var link = try fixture.made("games/link");
    try fixture.expectRefused(.link, .{ .installation = link }, &.{});
    link.incomplete = true;
    link.folder = try std.mem.concat(fixture.memory.allocator(), u8, &.{ link.folder, std.fs.path.sep_str });
    try fixture.expectRefused(.link, .{ .installation = link }, &.{});

    try stand_in.linkFolder(testing.io, try fixture.path("mine"), try fixture.path("games/one/mods"));
    try stand_in.linkFolder(testing.io, try fixture.path("mine/inside"), try fixture.path("games/one/saves/deep/mods"));
    try stand_in.linkFolder(testing.io, try fixture.path("games"), try fixture.path("games/one/loop"));
    // Windows lets only some users make links to files.
    fixture.tmp.dir.symLink(testing.io, "../../mine/note", "games/one/note", .{}) catch |err| if (builtin.os.tag != .windows) return err;
    // One that leads nowhere.
    try fixture.tmp.dir.createDir(testing.io, "soon", .default_dir);
    try stand_in.linkFolder(testing.io, try fixture.path("soon"), try fixture.path("games/one/broken"));
    try fixture.tmp.dir.deleteDir(testing.io, "soon");
    try testing.expectEqual(Event.done, try fixture.delete(.{ .installation = try fixture.made("games/one") }, &.{try fixture.path("mine")}));
    try fixture.expectGone("games/one");
    try fixture.expectThere(&.{ "games/note", "games/link", "mine/note", "mine/game.dat", "mine/inside/note" });
}

test "a folder that doesn't hold the game any more is refused, but not what an install left" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var installation = try fixture.made("mine");
    try fixture.expectRefused(.other, .{ .installation = installation }, &.{});
    installation.incomplete = true;
    try testing.expectEqual(Event.done, try fixture.delete(.{ .installation = installation }, &.{}));
    try fixture.expectGone("mine");
}

test "what is left of a copy is deleted, and nothing else on its word" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try fixture.expectRefused(.other, .{ .copy = try fixture.path("games/one") }, &.{});
    const dir = fixture.tmp.dir;
    try dir.createDirPath(testing.io, "games/two.partial/unfinished/copy/mods");
    try dir.writeFile(testing.io, .{ .sub_path = "games/two.partial/unfinished/copy/game.dat", .data = "half" });
    // The player put something in it.
    try dir.writeFile(testing.io, .{ .sub_path = "games/two.partial/note", .data = "kept" });
    try fixture.expectRefused(.other, .{ .copy = try fixture.path("games/two.partial") }, &.{});
    try dir.deleteFile(testing.io, "games/two.partial/note");
    try testing.expectEqual(Event.done, try fixture.delete(.{ .copy = try fixture.path("games/two.partial") }, &.{}));
    try fixture.expectGone("games/two.partial");
    try dir.createDirPath(testing.io, "games/two.partial");
    try testing.expectEqual(Event.done, try fixture.delete(.{ .copy = try fixture.path("games/two.partial") }, &.{}));
    try fixture.expectThere(&Fixture.all_files);
}

test "another folder at the path of the one the launcher made is refused" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var installation = try fixture.made("games/one");
    // Made after, with the same name and the same game.
    try fixture.tmp.dir.rename("games/one", fixture.tmp.dir, "away", testing.io);
    try fixture.tmp.dir.createDirPath(testing.io, "games/one/saves/deep/er");
    for (Fixture.all_files[0..3]) |file| try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = "mine" });
    for ([_]bool{ false, true }) |incomplete| {
        installation.incomplete = incomplete;
        try fixture.expectRefused(.another, .{ .installation = installation }, &.{});
    }
}

/// The stand-in game, whose folder is found to be what `finding` says.
fn gameThatFinds(comptime finding: enum { inside, unreadable }) Game {
    var game = stand_in.game;
    game.inspect = struct {
        fn inspect(arena: Allocator, _: Io, path: []const u8, _: ?[]const u8) contract.InspectError!contract.Inspection {
            return switch (finding) {
                .inside => .{ .installed = try std.fs.path.join(arena, &.{ path, "saves" }) },
                .unreadable => .{ .unreadable = error.AccessDenied },
            };
        }
    }.inspect;
    return game;
}

test "a folder with the game in a folder of it, or that can't be read, is refused" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const inside = gameThatFinds(.inside);
    const unreadable = gameThatFinds(.unreadable);
    var installation = try fixture.made("games/one");
    installation.game = &inside;
    try fixture.expectRefused(.other, .{ .installation = installation }, &.{});
    installation.game = &unreadable;
    try fixture.expectRefused(.unreadable, .{ .installation = installation }, &.{});
}

test "a file in the place of the folder is refused" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    var installation = try fixture.made("games/note");
    installation.incomplete = true;
    try fixture.expectRefused(.unreadable, .{ .installation = installation }, &.{});
    try fixture.expectRefused(.unreadable, .{ .copy = installation.folder }, &.{});
}

test "a place to keep that isn't there yet counts by the path it is given, and by the one it leads to" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try stand_in.linkFolder(testing.io, try fixture.path("games"), try fixture.path("way"));
    const what: What = .{ .installation = try fixture.made("way/one") };
    try fixture.expectRefused(.keeps, what, &.{try fixture.path("way/one/later")});
    try fixture.expectRefused(.keeps, what, &.{try fixture.path("games/one/later")});
}

test "a place to keep that can't be looked at keeps the folder" {
    // Windows says no more of such a link than that something is wrong, which the library then prints.
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const kept = try fixture.path("round");
    try fixture.tmp.dir.symLink(testing.io, "round", "round", .{});
    try fixture.expectRefused(.unreadable, .{ .installation = try fixture.made("games/one") }, &.{kept});
}

test "only a folder with the ending of a copy that isn't whole is one" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    // An empty one, and one with what such a copy holds.
    try fixture.tmp.dir.createDirPath(testing.io, "games/empty");
    try fixture.tmp.dir.createDirPath(testing.io, "games/two/unfinished/copy");
    for ([_][]const u8{ "games/empty", "games/two" }) |name| {
        try fixture.expectRefused(.other, .{ .copy = try fixture.path(name) }, &.{});
        try fixture.expectThere(&.{name});
    }
}

test "a link is deleted and not followed on a disk that doesn't tell what an entry is" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try stand_in.linkFolder(testing.io, try fixture.path("mine"), try fixture.path("games/one/mods"));
    const untelling = struct {
        fn dirRead(userdata: ?*anyopaque, reader: *Io.Dir.Reader, entries: []Io.Dir.Entry) Io.Dir.Reader.Error!usize {
            const count = try testing.io.vtable.dirRead(userdata, reader, entries);
            for (entries[0..count]) |*entry| entry.kind = .unknown;
            return count;
        }
    };
    var vtable = testing.io.vtable.*;
    vtable.dirRead = untelling.dirRead;
    const parent = try fixture.tmp.dir.openDir(testing.io, "games", .{});
    defer parent.close(testing.io);
    try deleteOwn(fixture.memory.allocator(), .{ .userdata = testing.io.userdata, .vtable = &vtable }, parent, "one", try fixture.path("games/one"));
    try fixture.expectGone("games/one");
    try fixture.expectThere(&.{ "games/note", "mine/note", "mine/inside/note" });
}

test "another disk that is in the folder keeps its files" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const linux = std.os.linux;
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const place = try fixture.memory.allocator().dupeSentinel(u8, try fixture.path("games/one/saves/deep/er"), 0);
    // Only an administrator can, such as the one of `unshare -rm`.
    if (linux.errno(linux.mount("tests", place, "tmpfs", 0, 0)) != .SUCCESS) return error.SkipZigTest;
    defer _ = linux.umount2(place, linux.MNT.DETACH);
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "games/one/saves/deep/er/other", .data = "kept" });
    const stopped = (try fixture.delete(.{ .installation = try fixture.made("games/one") }, &.{})).stopped;
    try testing.expectEqual(error.OtherDisk, stopped.err);
    try testing.expectEqualStrings(place, stopped.path);
    try fixture.expectThere(&.{ "games/one/saves/deep/er/other", "games/note" });
}

test "a folder says that it isn't whole from the first file that goes to the last" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const locked = try fixture.path("games/one/saves/deep/er");
    var held: ?Io.File = null;
    if (builtin.os.tag == .windows) {
        held = try stand_in.holdFile(try std.fs.path.join(fixture.memory.allocator(), &.{ locked, "save" }));
    } else if (!try stand_in.setWritable(testing.io, locked, false)) return error.SkipZigTest;
    var installation = try fixture.made("games/one");
    // Whatever the disk lists first, the mark tells whether something went.
    const stopped = (try fixture.delete(.{ .installation = installation }, &.{})).stopped;
    try testing.expectEqual(stopped.touched, try mark.isIn(testing.io, installation.folder));
    // What an install left says so already, and goes on saying it.
    installation.incomplete = true;
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "games/one/" ++ mark.name, .data = "" });
    try testing.expect(try fixture.delete(.{ .installation = installation }, &.{}) == .stopped);
    try testing.expect(try mark.isIn(testing.io, installation.folder));
    if (held) |file| file.close(testing.io) else _ = try stand_in.setWritable(testing.io, locked, true);
    try testing.expectEqual(Event.done, try fixture.delete(.{ .installation = installation }, &.{}));
    try fixture.expectGone("games/one");
}

test "a file that can't be deleted is named, and whether anything was" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    const locked = try fixture.path("games/one/saves/deep/er");
    // The only file left, so that nothing goes before it.
    try fixture.tmp.dir.deleteFile(testing.io, "games/one/saves/save");
    try fixture.tmp.dir.deleteFile(testing.io, "games/one/game.dat");
    var held: ?Io.File = null;
    if (builtin.os.tag == .windows) {
        held = try stand_in.holdFile(try std.fs.path.join(fixture.memory.allocator(), &.{ locked, "save" }));
    } else if (!try stand_in.setWritable(testing.io, locked, false)) return error.SkipZigTest;
    var installation = try fixture.made("games/one");
    installation.incomplete = true;
    const stopped = (try fixture.delete(.{ .installation = installation }, &.{})).stopped;
    try testing.expectEqualStrings(try std.fs.path.join(fixture.memory.allocator(), &.{ locked, "save" }), stopped.path);
    try testing.expect(stopped.err == error.FileBusy or stopped.err == error.AccessDenied or stopped.err == error.PermissionDenied);
    try testing.expect(!stopped.touched);
    try fixture.expectThere(&.{"games/one/saves/deep/er/save"});
    if (held) |file| file.close(testing.io) else _ = try stand_in.setWritable(testing.io, locked, true);
    try testing.expectEqual(Event.done, try fixture.delete(.{ .installation = installation }, &.{}));
    try fixture.expectGone("games/one");
}
