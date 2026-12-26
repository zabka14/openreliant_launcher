//! What the launcher knows and does, without its window: the engines, the installations, what the
//! player picks, and the game while it runs. The screens show it and call it, and the program calls
//! `update` at each frame.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const condition = @import("condition.zig");
const copy = @import("copy.zig");
const engines = @import("engines.zig");
const contract = @import("game.zig");
const Game = contract.Game;
const jobs = @import("job.zig");
const launch = @import("launch.zig");
const library = @import("library.zig");
const Problem = @import("problem.zig").Problem;
const Settings = @import("settings.zig").Settings;
const stand_in = @import("stand_in.zig");
const State = @import("state.zig").State;

/// The file in the folder of logs that takes what the engine writes to its standard error.
const errors_name = "game-errors.txt";

/// Looking at what the player picked, apart from the interface: a folder may be on a slow disk, and
/// a program takes its time to answer.
const Check = jobs.Job(union(enum) {
    folder: Looked,
    engine: engines.Answer,
    failed: anyerror,
}, void);

const Looked = struct {
    inspection: contract.Inspection,
    /// What the folder that holds the game is like. Null when none does.
    condition: ?condition.Condition,
};

/// What a check is for.
const Purpose = union(enum) {
    /// A folder for a new installation.
    add,
    /// The folder where the installation with this id is now.
    locate: []const u8,
    engine,
};

/// Looking at every installation and engine of the list as the launcher starts, since they may have
/// changed.
const Survey = jobs.Job(union(enum) {
    folder: struct { id: []const u8, path: []const u8, condition: condition.Condition },
    engine: struct { id: []const u8, answer: engines.Answer },
    failed: anyerror,
}, void);

pub const Launcher = struct {
    gpa: Allocator,
    io: Io,
    wake: ?jobs.Wake,
    settings: *Settings,
    /// The game the launcher shows.
    game: *const Game,
    engines: engines.Engines,
    library: library.Library,
    surveying: ?*Survey = null,
    checking: ?struct { job: *Check, path: []const u8, purpose: Purpose } = null,
    copying: ?Copying = null,
    playing: ?*launch.Launch = null,
    notice: ?Notice = null,
    notice_memory: std.heap.ArenaAllocator,

    /// The game of an installation while it is copied.
    pub const Copying = struct {
        job: *copy.Copy,
        /// The installation, which takes the copy.
        id: []const u8,
        /// The folder the copy goes in.
        parent: []const u8,
        /// Null until the files are counted.
        progress: ?copy.Progress = null,
    };

    /// The last thing that went wrong.
    pub const Notice = struct {
        kind: std.meta.Tag(Problem),
        text: []const u8,
    };

    /// Starts looking at the installations and engines of the list, which `state` waits for.
    /// `settings` and `games` must outlive the launcher. `wake` is called from other threads when
    /// there is something for `update`.
    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake, settings: *Settings, games: []const *const Game) Allocator.Error!Launcher {
        var known: engines.Engines = try .load(gpa, settings, games);
        errdefer known.deinit();
        const installations: library.Library = try .load(gpa, settings, games);
        var launcher: Launcher = .{
            .gpa = gpa,
            .io = io,
            .wake = wake,
            .settings = settings,
            .game = if (installations.current()) |shown| shown.game else games[0],
            .engines = known,
            .library = installations,
            .notice_memory = .init(gpa),
        };
        errdefer launcher.library.deinit();
        try launcher.startSurvey();
        return launcher;
    }

    /// A game that runs goes on.
    pub fn deinit(launcher: *Launcher) void {
        if (launcher.surveying) |surveying| surveying.destroy();
        if (launcher.checking) |checking| checking.job.destroy();
        // A copy that isn't whole is removed.
        if (launcher.copying) |copying| copying.job.destroy();
        if (launcher.playing) |playing| playing.destroy();
        launcher.library.deinit();
        launcher.engines.deinit();
        launcher.notice_memory.deinit();
        launcher.* = undefined;
    }

    /// The installation that Play starts.
    pub fn installation(launcher: *const Launcher) ?library.Installation {
        return launcher.library.current();
    }

    /// The engine that Play starts: the installation's own, or the one chosen before there was an
    /// installation.
    pub fn engine(launcher: *const Launcher) ?engines.Installed {
        return launcher.engineOf(launcher.installation());
    }

    fn engineOf(launcher: *const Launcher, installed: ?library.Installation) ?engines.Installed {
        const own = if (installed) |given| given.engine else null;
        return launcher.engines.find(own orelse launcher.engines.chosen orelse return null);
    }

    /// The state of the installation shown: null when there is none, or while the launcher looks.
    pub fn state(launcher: *const Launcher) ?State {
        return launcher.stateOf(launcher.installation() orelse return null);
    }

    /// The state of an installation of the list, or null while the launcher looks.
    pub fn stateOf(launcher: *const Launcher, installed: library.Installation) ?State {
        return .of(installed, launcher.engineOf(installed));
    }

    /// Whether the player can pick a folder or an engine, or change the list.
    pub fn canPick(launcher: *const Launcher) bool {
        return launcher.checking == null and launcher.copying == null and launcher.playing == null;
    }

    pub fn canPlay(launcher: *const Launcher) bool {
        const known = launcher.state() orelse return false;
        const installed = launcher.engine() orelse return false;
        return launcher.canPick() and known.allows(.play) and installed.isUsable();
    }

    fn startSurvey(launcher: *Launcher) Allocator.Error!void {
        const installations = launcher.library.items.items;
        const known = launcher.engines.items.items;
        if (installations.len == 0 and known.len == 0) return;
        const job: *Survey = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const arena = job.arena();
        // What the launcher shows comes first: another folder may be on a disk that is slow to answer.
        const folders = try arena.dupe(library.Installation, installations);
        if (launcher.library.selected) |shown| std.mem.swap(library.Installation, &folders[0], &folders[shown]);
        const programs = try arena.dupe(engines.Installed, known);
        if (launcher.engine()) |shown| for (programs) |*program| {
            if (std.mem.eql(u8, program.id, shown.id)) std.mem.swap(engines.Installed, &programs[0], program);
        };
        job.start(survey, .{ folders, programs }) catch |err| {
            try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.surveying = job;
    }

    /// What `folders` and `programs` point at is in the lists' memory, which lives longer than the job.
    fn survey(job: *Survey, folders: []const library.Installation, programs: []const engines.Installed) Io.Cancelable!void {
        surveyAll(job, folders, programs) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
    }

    fn surveyAll(job: *Survey, folders: []const library.Installation, programs: []const engines.Installed) !void {
        const first = @min(1, folders.len);
        try surveyFolders(job, folders[0..first]);
        for (programs) |program| try job.send(.{ .engine = .{ .id = program.id, .answer = try engines.askAgain(job.arena(), job.io, program) } });
        try surveyFolders(job, folders[first..]);
    }

    fn surveyFolders(job: *Survey, folders: []const library.Installation) !void {
        for (folders) |installed| try job.send(.{ .folder = .{
            .id = installed.id,
            .path = installed.folder,
            .condition = try condition.look(job.arena(), job.io, installed.game, installed.folder),
        } });
    }

    /// Looks for the game in the folder `path`, and adds it to the installations. When it is in the
    /// list already, that installation is shown.
    pub fn pickFolder(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        try launcher.startCheck(checkFolder, path, .add);
    }

    /// Looks for the game in the folder `path`, where the installation shown is now.
    pub fn locate(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        const installed = launcher.installation() orelse return;
        try launcher.startCheck(checkFolder, path, .{ .locate = installed.id });
    }

    /// Takes the installation `id` off the list, and leaves its files alone.
    pub fn remove(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        if (!launcher.canPick()) return;
        launcher.notice = null;
        launcher.library.remove(id) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.keep();
    }

    /// Copies the game of the installation shown into a new folder in `parent`. The installation is
    /// in that folder from then on, and its old folder stays as it was.
    pub fn copyTo(launcher: *Launcher, parent: []const u8) Allocator.Error!void {
        const installed = launcher.installation() orelse return;
        if (!launcher.canPick()) return;
        launcher.notice = null;
        const job: *copy.Copy = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const name = std.fs.path.basename(installed.folder);
        const command: copy.Command = .{
            .from = installed.folder,
            .parent = try job.arena().dupe(u8, parent),
            // The game may be at the root of a disc, which has no name.
            .name = if (name.len > 0) name else installed.game.id,
        };
        job.start(copy.run, .{command}) catch |err| {
            try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.copying = .{ .job = job, .id = installed.id, .parent = command.parent };
    }

    /// Asks the copy to stop. It is over once what it had made is removed.
    pub fn cancelCopy(launcher: *Launcher) void {
        if (launcher.copying) |copying| copying.job.cancel();
    }

    /// Asks the program at `path` for its version, and makes it the engine.
    pub fn pickEngine(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        try launcher.startCheck(checkEngine, path, .engine);
    }

    fn startCheck(launcher: *Launcher, comptime work: anytype, given: []const u8, purpose: Purpose) Allocator.Error!void {
        if (!launcher.canPick()) return;
        launcher.notice = null;
        const job: *Check = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const path = try job.arena().dupe(u8, given);
        job.start(work, .{ launcher.game, path }) catch |err| {
            try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.checking = .{ .job = job, .path = path, .purpose = purpose };
    }

    fn checkFolder(job: *Check, game: *const Game, path: []const u8) Io.Cancelable!void {
        const looked = lookIn(job, game, path) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
        try job.send(.{ .folder = looked });
    }

    fn lookIn(job: *Check, game: *const Game, path: []const u8) contract.InspectError!Looked {
        const inspection = try game.inspect(job.arena(), job.io, path);
        return .{
            .inspection = inspection,
            .condition = if (inspection == .installed) try condition.look(job.arena(), job.io, game, inspection.installed) else null,
        };
    }

    fn checkEngine(job: *Check, game: *const Game, path: []const u8) Io.Cancelable!void {
        const answer = engines.ask(job.arena(), job.io, game.engine, path) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
        try job.send(.{ .engine = answer });
    }

    /// Starts the game. Does nothing when it can't be played or runs already.
    pub fn play(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canPlay()) return;
        launcher.notice = null;
        const installed = launcher.installation().?;
        const job: *launch.Launch = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const arena = job.arena();
        const program = try arena.dupe(u8, launcher.engine().?.program);
        const folder = try arena.dupe(u8, installed.folder);
        const command: launch.Command = .{
            .argv = try std.mem.concat(arena, []const u8, &.{ &.{program}, try installed.game.arguments(arena, folder) }),
            .errors = if (launcher.settings.folder) |data|
                try std.fs.path.join(arena, &.{ try data.join(arena, .logs), errors_name })
            else
                null,
        };
        job.start(launch.run, .{command}) catch |err| {
            try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.playing = job;
    }

    /// Takes in what happened since the last call. Called at each frame, and when there is no frame
    /// to draw.
    pub fn update(launcher: *Launcher) Allocator.Error!void {
        if (launcher.surveying) |surveying| {
            while (surveying.next()) |event| switch (event) {
                // The player may have changed the list since.
                .folder => |looked| if (launcher.library.find(looked.id)) |installed| {
                    if (std.mem.eql(u8, installed.folder, looked.path)) try launcher.library.setCondition(looked.id, looked.condition);
                },
                .engine => |asked| {
                    const changed = launcher.engines.answered(asked.id, asked.answer) catch |err| {
                        try launcher.report(.{ .not_kept = err });
                        continue;
                    };
                    if (changed) try launcher.keep();
                },
                .failed => |err| try launcher.report(.{ .no_thread = err }),
            };
            if (surveying.isOver()) {
                surveying.destroy();
                launcher.surveying = null;
            }
        }
        if (launcher.checking) |checking| {
            // The event is the last thing the job sends, and what it points at is the job's.
            if (checking.job.next()) |event| switch (event) {
                .folder => |looked| try launcher.tookFolder(checking.path, checking.purpose, looked),
                .engine => |answer| try launcher.tookEngine(checking.path, answer),
                .failed => |err| try launcher.report(.{ .no_thread = err }),
            };
            if (checking.job.isOver()) {
                checking.job.destroy();
                launcher.checking = null;
            }
        }
        if (launcher.copying) |*copying| {
            while (copying.job.next()) |event| switch (event) {
                .progress => |progress| copying.progress = progress,
                .done => |folder| try launcher.tookCopy(copying.id, folder),
                .no_room => |room| try launcher.report(.{ .no_room = .{ .folder = copying.parent, .needed = room.needed, .free = room.free } }),
                .failed => |failed| try launcher.report(.{ .copy_failed = .{ .path = failed.path, .err = failed.err } }),
                .left => |folder| try launcher.report(.{ .copy_left = folder }),
            };
            if (copying.job.isOver()) {
                copying.job.destroy();
                launcher.copying = null;
            }
        }
        if (launcher.playing) |playing| {
            if (playing.next()) |event| switch (event) {
                .ended => |ended| if (!ended.success()) try launcher.report(.game_failed),
                .unstartable => |err| try launcher.report(.{ .game_unstartable = .{ .program = launcher.engine().?.program, .err = err } }),
            };
            if (playing.isOver()) {
                playing.destroy();
                launcher.playing = null;
            }
        }
    }

    fn tookFolder(launcher: *Launcher, path: []const u8, purpose: Purpose, looked: Looked) Allocator.Error!void {
        switch (looked.inspection) {
            .installed => |folder| {
                const there = try launcher.library.at(launcher.game, folder);
                const id = switch (purpose) {
                    .locate => |id| id: {
                        // It may be back where it was.
                        if (there) |other| if (!std.mem.eql(u8, other.id, id)) return launcher.report(.{ .already_listed = folder });
                        if (there == null) launcher.library.relocate(id, folder, false) catch |err| return launcher.report(.{ .not_kept = err });
                        break :id id;
                    },
                    .add, .engine => id: {
                        launcher.library.add(.{
                            .game = launcher.game,
                            .folder = folder,
                            .made = false,
                            .engine = if (launcher.engine()) |installed| installed.id else null,
                        }) catch |err| return launcher.report(.{ .not_kept = err });
                        break :id launcher.installation().?.id;
                    },
                };
                if (looked.condition) |found| try launcher.library.setCondition(id, found);
                try launcher.keep();
            },
            .missing => |file| try launcher.report(.{ .file_missing = .{ .folder = path, .file = file } }),
            .no_folder => try launcher.report(.{ .no_folder = path }),
            .unreadable => |err| try launcher.report(.{ .folder_unreadable = .{ .folder = path, .err = err } }),
        }
    }

    /// The installation `id` was copied to `folder`, which the launcher made.
    fn tookCopy(launcher: *Launcher, id: []const u8, folder: []const u8) Allocator.Error!void {
        launcher.library.relocate(id, folder, true) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.library.setCondition(id, .writable);
        try launcher.keep();
    }

    fn tookEngine(launcher: *Launcher, path: []const u8, answer: engines.Answer) Allocator.Error!void {
        switch (answer) {
            .version => |version| {
                launcher.useEngine(.external, path, version) catch |err| return launcher.report(.{ .not_kept = err });
                try launcher.keep();
            },
            .too_old => |version| try launcher.report(.{ .engine_too_old = version }),
            .stranger => try launcher.report(.{ .not_engine = path }),
            .unstartable => |err| try launcher.report(.{ .engine_unstartable = .{ .program = path, .err = err } }),
        }
    }

    /// Adds the engine at `path` to the list, for the installation shown and for new ones.
    fn useEngine(launcher: *Launcher, kind: engines.Kind, path: []const u8, version: engines.Version) !void {
        const installed = try launcher.engines.add(launcher.game.engine, kind, path, version);
        try launcher.engines.choose(installed.id);
        try launcher.library.setEngine(installed.id);
    }

    /// Writes the settings. What can't be written still holds until the launcher closes.
    fn keep(launcher: *Launcher) Allocator.Error!void {
        launcher.settings.save(launcher.io) catch |err| try launcher.report(.{ .not_kept = err });
    }

    /// Shows a problem, in place of the last one.
    pub fn report(launcher: *Launcher, problem: Problem) Allocator.Error!void {
        launcher.notice = null;
        _ = launcher.notice_memory.reset(.retain_capacity);
        launcher.notice = .{ .kind = problem, .text = try problem.words(launcher.notice_memory.allocator(), launcher.game) };
    }
};

const testing = std.testing;
const test_games = [_]*const Game{&stand_in.game};

/// A launcher whose data folder is in the folder of a stand-in for the engine.
const Fixture = struct {
    program: stand_in.Program,
    settings: Settings,
    launcher: Launcher,

    fn create() !*Fixture {
        const fixture = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(fixture);
        fixture.program = try .create("engine");
        errdefer fixture.program.destroy();
        try fixture.program.reply("version", .{ .stdout = "engine 1.1.0-rc.9\n" });
        try fixture.open();
        return fixture;
    }

    fn destroy(fixture: *Fixture) void {
        fixture.close();
        fixture.program.destroy();
        testing.allocator.destroy(fixture);
    }

    fn open(fixture: *Fixture) !void {
        fixture.settings = try .load(testing.allocator, testing.io, .{ .path = try fixture.path("data") });
        fixture.launcher = try .init(testing.allocator, testing.io, null, &fixture.settings, &test_games);
    }

    fn close(fixture: *Fixture) void {
        fixture.launcher.deinit();
        fixture.settings.deinit();
    }

    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        return std.fs.path.join(fixture.program.arena(), &.{ fixture.program.folder, name });
    }

    /// Makes a folder that holds the stand-in game, and returns its path.
    fn makeGame(fixture: *Fixture, name: []const u8) ![]const u8 {
        const folder = try fixture.path(name);
        try Io.Dir.cwd().createDirPath(testing.io, folder);
        const file = try std.fs.path.join(fixture.program.arena(), &.{ folder, "game.dat" });
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = "" });
        return folder;
    }

    /// Lets the frames pass until nothing runs.
    fn settle(fixture: *Fixture) !void {
        for (0..2000) |_| {
            try fixture.launcher.update();
            if (fixture.launcher.canPick() and fixture.launcher.surveying == null) return;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    /// Closes the launcher and starts it again.
    fn restart(fixture: *Fixture) !void {
        fixture.close();
        try fixture.open();
        try fixture.settle();
    }

    /// Picks a folder that holds the game, and the engine.
    fn pickBoth(fixture: *Fixture, folder: []const u8) !void {
        try fixture.launcher.pickFolder(folder);
        try fixture.settle();
        try fixture.launcher.pickEngine(fixture.program.path);
        try fixture.settle();
    }

    fn expectState(fixture: *Fixture, expected: std.meta.Tag(State)) !void {
        try testing.expectEqual(expected, std.meta.activeTag(fixture.launcher.state() orelse return error.TestExpectedState));
    }

    fn expectNotice(fixture: *Fixture, kind: std.meta.Tag(Problem)) !void {
        try testing.expectEqual(kind, (fixture.launcher.notice orelse return error.TestExpectedNotice).kind);
    }
};

test "a folder and an engine picked by hand are found again at the next start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try testing.expect(!launcher.canPlay());
    const folder = try fixture.makeGame("game");
    // In either order: here the engine first.
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try testing.expectFmt("1.1.0-rc.9", "{f}", .{launcher.engine().?.version});
    try testing.expect(!launcher.canPlay());
    try launcher.pickFolder(folder);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.canPlay());

    fixture.close();
    try fixture.open();
    // The folder and the engine may have changed since: they are looked at first.
    try testing.expectEqual(null, launcher.state());
    try testing.expect(!launcher.canPlay());
    try fixture.settle();
    try testing.expectEqual(State.ready, launcher.state().?);
    try testing.expect(launcher.canPlay());
    try testing.expectEqualStrings(folder, launcher.installation().?.folder);
    try testing.expect(!launcher.installation().?.made);
    try testing.expectEqualStrings(fixture.program.path, launcher.engine().?.program);
    try testing.expectEqualStrings(launcher.installation().?.engine.?, launcher.engine().?.id);
}

test "an engine picked after the folder is the installation's" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try testing.expectEqual(null, launcher.installation().?.engine);
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try testing.expectEqualStrings(launcher.engine().?.id, launcher.installation().?.engine.?);
    // Another folder takes it too.
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expect(launcher.canPlay());
}

test "what isn't the game or the engine is refused, and what was there stays" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const folder = try fixture.makeGame("game");
    try launcher.pickFolder(folder);
    try fixture.settle();
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();

    try launcher.pickFolder(fixture.program.folder);
    try fixture.settle();
    try fixture.expectNotice(.file_missing);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, "game.dat") != null);
    try fixture.program.reply("version", .{ .stdout = "engine 1.0.2\n" });
    try launcher.pickEngine(fixture.program.path);
    try testing.expectEqual(null, launcher.notice);
    try fixture.settle();
    try fixture.expectNotice(.engine_too_old);
    try fixture.program.reply("version", .{ .stdout = "something else\n" });
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try fixture.expectNotice(.not_engine);

    try testing.expectEqualStrings(folder, launcher.installation().?.folder);
    try testing.expectFmt("1.1.0-rc.9", "{f}", .{launcher.engine().?.version});
}

test "Play starts the engine with the game's folder, once at a time" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const folder = try fixture.makeGame("game");
    try launcher.pickFolder(folder);
    try fixture.settle();
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try fixture.program.tmp.dir.deleteFile(testing.io, "arguments.txt");

    try fixture.program.hold();
    try launcher.play();
    const expected = try std.fmt.allocPrint(fixture.program.arena(), "--play\n{s}\n", .{folder});
    try testing.expectEqualStrings(expected, try fixture.program.arguments());
    try launcher.update();
    try testing.expect(launcher.playing != null);
    try testing.expect(!launcher.canPlay());
    try testing.expect(!launcher.canPick());
    // Pressing it again does nothing.
    try fixture.program.tmp.dir.deleteFile(testing.io, "arguments.txt");
    try launcher.play();
    try fixture.program.release();
    try fixture.settle();
    try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "arguments.txt", .{}));
    try testing.expect(launcher.canPlay());
    try testing.expectEqual(null, launcher.notice);

    try fixture.program.reply("play", .{ .stderr = "error: Broken\n", .exit = 1 });
    try launcher.play();
    try fixture.settle();
    try fixture.expectNotice(.game_failed);
    const errors = try fixture.program.tmp.dir.readFileAlloc(testing.io, "data/logs/game-errors.txt", fixture.program.arena(), .unlimited);
    try testing.expectEqualStrings("error: Broken\n", errors);
}

test "an installation whose folder is gone is located again, or removed from the list" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const other = try fixture.makeGame("other");
    try fixture.pickBoth(other);
    try fixture.pickBoth(try fixture.makeGame("game"));
    const id = try fixture.program.arena().dupe(u8, launcher.installation().?.id);
    try fixture.program.tmp.dir.rename("game", fixture.program.tmp.dir, "moved", testing.io);
    try fixture.restart();
    try fixture.expectState(.not_found);
    try testing.expect(!launcher.canPlay());

    // Not where another installation is, nor where there is no game.
    try launcher.locate(other);
    try fixture.settle();
    try fixture.expectNotice(.already_listed);
    try launcher.locate(try fixture.path("data"));
    try fixture.settle();
    try fixture.expectNotice(.file_missing);
    try fixture.expectState(.not_found);

    const moved = try fixture.path("moved");
    try launcher.locate(moved);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try fixture.restart();
    try testing.expect(launcher.canPlay());
    try testing.expectEqualStrings(id, launcher.installation().?.id);
    try testing.expectEqualStrings(moved, launcher.installation().?.folder);

    try launcher.remove(id);
    try fixture.restart();
    try testing.expectEqualStrings(other, launcher.installation().?.folder);
    try launcher.remove(launcher.installation().?.id);
    try testing.expectEqual(null, launcher.state());
    try testing.expect(!launcher.canPlay());
    // The files are the player's.
    try fixture.program.tmp.dir.access(testing.io, "moved/game.dat", .{});
}

test "a folder that is back where it was is found again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const folder = try fixture.makeGame("game");
    try fixture.pickBoth(folder);
    const dir = fixture.program.tmp.dir;
    try dir.rename("game", dir, "away", testing.io);
    try fixture.restart();
    try fixture.expectState(.not_found);
    try dir.rename("away", dir, "game", testing.io);
    try launcher.locate(folder);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.canPlay());
}

test "an install that didn't end is incomplete, whatever the folder holds" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth(try fixture.makeGame("game"));
    try launcher.library.setIncomplete(launcher.installation().?.id, true);
    try launcher.settings.save(testing.io);
    try fixture.restart();
    try fixture.expectState(.incomplete);
    try testing.expect(!launcher.canPlay());
}

test "the engine is asked again at each start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth(try fixture.makeGame("game"));
    try fixture.program.reply("version", .{ .stdout = "engine 1.0.2\n" });
    try fixture.restart();
    try fixture.expectState(.no_engine);
    try testing.expect(launcher.state().?.no_engine.? == .too_old);
    try testing.expect(!launcher.canPlay());

    try fixture.program.reply("version", .{ .stdout = "engine 1.2.0\n" });
    try fixture.restart();
    try testing.expect(launcher.canPlay());
    try testing.expectFmt("1.2.0", "{f}", .{launcher.engine().?.version});

    try Io.Dir.cwd().deleteFile(testing.io, fixture.program.path);
    try fixture.restart();
    try testing.expectEqual(error.FileNotFound, launcher.state().?.no_engine.?.unstartable);
}

test "a game in a folder that can't be written to is copied elsewhere" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const folder = try fixture.makeGame("game");
    defer _ = stand_in.setWritable(testing.io, folder, true) catch {};
    if (!try stand_in.setWritable(testing.io, folder, false)) return error.SkipZigTest;
    // Seen as the folder is picked, and at the next start.
    try fixture.pickBoth(folder);
    try fixture.expectState(.not_writable);
    try fixture.restart();
    try fixture.expectState(.not_writable);
    // The game runs all the same.
    try testing.expect(launcher.canPlay());

    // One that is stopped changes nothing.
    try launcher.copyTo(try fixture.path("mine"));
    try testing.expect(!launcher.canPick());
    launcher.cancelCopy();
    try fixture.settle();
    if (launcher.state().? == .not_writable) {
        try testing.expectEqualStrings(folder, launcher.installation().?.folder);
        try testing.expectEqual(null, launcher.notice);
        try launcher.copyTo(try fixture.path("mine"));
        try fixture.settle();
    }
    try testing.expectEqual(null, launcher.notice);
    try fixture.restart();
    try fixture.expectState(.ready);
    const installed = launcher.installation().?;
    try testing.expectEqualStrings(try std.fs.path.join(fixture.program.arena(), &.{ fixture.program.folder, "mine", "game" }), installed.folder);
    try testing.expect(installed.made);
    try testing.expectEqual(1, launcher.library.items.items.len);
    try testing.expectEqualStrings(launcher.engine().?.id, installed.engine.?);
    try fixture.program.tmp.dir.access(testing.io, "game/game.dat", .{});
}

test "a folder that is already in the list shows the installation that is there" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const first = try fixture.makeGame("first");
    try fixture.pickBoth(first);
    try fixture.pickBoth(try fixture.makeGame("second"));
    try launcher.pickFolder(first);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(2, launcher.library.items.items.len);
    try testing.expectEqualStrings(first, launcher.installation().?.folder);
    try testing.expect(launcher.canPlay());
}

test "choices that can't be saved hold until the launcher closes, and the player is told" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    // A file stands where the data folder goes.
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "data", .data = "" });
    try fixture.launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.expectNotice(.not_kept);
    try testing.expect(fixture.launcher.installation() != null);
}
