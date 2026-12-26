//! What the launcher knows and does, without its window: the engines, the installations, what the
//! player picks, and the game while it runs. The screens show it and call it, and the program calls
//! `update` at each frame.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const downloads = @import("download.zig");
const engines = @import("engines.zig");
const fetch = @import("fetch.zig");
const contract = @import("game.zig");
const Game = contract.Game;
const jobs = @import("job.zig");
const crash = @import("crash.zig");
const Entry = @import("data_folder.zig").Entry;
const held = @import("held.zig");
const launch = @import("launch.zig");
const library = @import("library.zig");
const Pace = @import("pace.zig").Pace;
const Problem = @import("problem.zig").Problem;
const Settings = @import("settings.zig").Settings;
const stand_in = @import("stand_in.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;
const Store = @import("store.zig").Store;

/// The file in the folder of logs that takes what the engine writes to its standard error.
const errors_name = "game-errors.txt";

/// Looking at what the player picked, apart from the interface: a folder may be on a slow disk, and
/// a program takes its time to answer.
const Check = jobs.Job(union(enum) {
    folder: contract.Inspection,
    engine: engines.Answer,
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
    checking: ?struct { job: *Check, path: []const u8 } = null,
    /// The game that Play started. `gameRuns` says whether one runs.
    playing: ?*launch.Launch = null,
    /// Where engines are downloaded from. The program sets it; without it nothing is downloaded.
    network: ?fetch.Network = null,
    /// Whether to download pre-releases too.
    prereleases: bool = false,
    getting: ?Getting = null,
    /// Set while a game that an earlier run of the launcher started goes on. How it ends isn't known.
    left_running: ?Pace = null,
    turn: ?Turn = null,
    notice: ?Notice = null,
    notice_memory: std.heap.ArenaAllocator,

    /// The last thing that went wrong.
    pub const Notice = struct {
        kind: std.meta.Tag(Problem),
        text: []const u8,
        /// When the game stopped with an error: the file to read about it, and the page to report it.
        log: ?[]const u8 = null,
        report: ?[]const u8 = null,
    };

    /// The engine that is being downloaded.
    pub const Getting = struct {
        job: *downloads.Download,
        /// Null until the job says.
        step: ?downloads.Step = null,
        progress: ?downloads.Progress = null,
    };

    /// What the game just did, for the window to step aside and come back.
    pub const Turn = enum { started, ended };

    /// `settings` and `games` must outlive the launcher. `wake` is called from other threads when
    /// there is something for `update`.
    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake, settings: *Settings, games: []const *const Game) Allocator.Error!Launcher {
        var known: engines.Engines = try .load(gpa, settings, games);
        errdefer known.deinit();
        const installations: library.Library = try .load(gpa, settings, games);
        const left_running = if (settings.folder) |data| isGameHeld(io, data.path) else false;
        return .{
            .gpa = gpa,
            .io = io,
            .wake = wake,
            .settings = settings,
            .game = if (installations.current()) |shown| shown.game else games[0],
            .engines = known,
            .library = installations,
            .left_running = if (left_running) .{} else null,
            .notice_memory = .init(gpa),
        };
    }

    /// A game that runs goes on.
    pub fn deinit(launcher: *Launcher) void {
        if (launcher.checking) |checking| checking.job.destroy();
        if (launcher.playing) |playing| playing.destroy();
        if (launcher.getting) |getting| getting.job.destroy();
        launcher.library.deinit();
        launcher.engines.deinit();
        launcher.notice_memory.deinit();
        launcher.* = undefined;
    }

    /// What the launcher does by itself when it opens: it gets the engine when it has none.
    pub fn begin(launcher: *Launcher) Allocator.Error!void {
        if (launcher.engine() == null) try launcher.download();
    }

    /// The installation that Play starts.
    pub fn installation(launcher: *const Launcher) ?library.Installation {
        return launcher.library.current();
    }

    /// The engine that Play starts: the installation's own, or the one chosen before there was an
    /// installation.
    pub fn engine(launcher: *const Launcher) ?engines.Installed {
        const own = if (launcher.installation()) |installed| installed.engine else null;
        return launcher.engines.find(own orelse launcher.engines.chosen orelse return null);
    }

    /// Whether the game runs, or is being started: the one place that knows. While it does, nothing
    /// may change its engine or write its files, since it writes some of them itself as it ends.
    pub fn gameRuns(launcher: *const Launcher) bool {
        return launcher.playing != null or launcher.left_running != null;
    }

    /// What the game did since the last call.
    pub fn takeTurn(launcher: *Launcher) ?Turn {
        defer launcher.turn = null;
        return launcher.turn;
    }

    /// Whether the game holds its file in the data folder `path`.
    fn isGameHeld(io: Io, path: []const u8) bool {
        const folder = Io.Dir.cwd().openDir(io, path, .{}) catch return false;
        defer folder.close(io);
        return held.isHeld(io, folder, Entry.running.name());
    }

    /// Whether the player can pick a folder or an engine.
    pub fn canPick(launcher: *const Launcher) bool {
        return launcher.checking == null and !launcher.gameRuns();
    }

    /// Not during a download, which would change the engine under the game.
    pub fn canPlay(launcher: *const Launcher) bool {
        return launcher.canPick() and launcher.getting == null and launcher.installation() != null and launcher.engine() != null;
    }

    /// Whether the player needs the engine to be downloaded: there is none, or it couldn't be started.
    pub fn canDownload(launcher: *const Launcher) bool {
        if (launcher.network == null or launcher.getting != null or launcher.gameRuns()) return false;
        return launcher.engine() == null or (launcher.notice != null and launcher.notice.?.kind == .game_unstartable);
    }

    /// Downloads the latest release of the engine, and makes it the engine.
    pub fn download(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canDownload()) return;
        launcher.notice = null;
        const folder = launcher.settings.folder orelse return launcher.report(.{ .download_failed = error.NoFolder });
        const job: *downloads.Download = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        job.start(downloads.run, .{downloads.Order{
            .network = launcher.network.?,
            .engine = launcher.game.engine,
            .store = try .in(folder, job.arena()),
            .prereleases = launcher.prereleases,
        }}) catch |err| {
            try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.getting = .{ .job = job };
    }

    /// Stops the download. It is over a moment later.
    pub fn cancelDownload(launcher: *Launcher) void {
        if (launcher.getting) |getting| getting.job.cancel();
    }

    /// Looks for the game in the folder `path`, and adds it to the installations.
    pub fn pickFolder(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        try launcher.startCheck(checkFolder, path);
    }

    /// Asks the program at `path` for its version, and makes it the engine.
    pub fn pickEngine(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        try launcher.startCheck(checkEngine, path);
    }

    fn startCheck(launcher: *Launcher, comptime work: anytype, given: []const u8) Allocator.Error!void {
        if (!launcher.canPick()) return;
        launcher.notice = null;
        const job: *Check = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const path = try job.arena().dupe(u8, given);
        job.start(work, .{ launcher.game, path }) catch |err| {
            try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.checking = .{ .job = job, .path = path };
    }

    fn checkFolder(job: *Check, game: *const Game, path: []const u8) Io.Cancelable!void {
        const inspection = game.inspect(job.arena(), job.io, path) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
        try job.send(.{ .folder = inspection });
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
        const chosen = launcher.engine().?;
        const program = try arena.dupe(u8, chosen.program);
        const folder = try arena.dupe(u8, installed.folder);
        var command: launch.Command = .{
            .argv = try std.mem.concat(arena, []const u8, &.{ &.{program}, try installed.game.arguments(arena, folder) }),
            .errors = null,
        };
        if (launcher.settings.folder) |data| {
            const logs = try data.join(arena, .logs);
            command.errors = try std.fs.path.join(arena, &.{ logs, errors_name });
            command.held = .{ .folder = data.path, .name = Entry.running.name() };
            command.crash = .{
                .folder = logs,
                .log = try std.fs.path.join(arena, &.{ folder, chosen.engine.log }),
                .game = installed.game.name,
                .engine = try std.fmt.allocPrint(arena, "{s} {f}", .{ chosen.engine.name, chosen.version }),
            };
        }
        job.start(launch.run, .{command}) catch |err| {
            try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.playing = job;
    }

    /// Takes in what happened since the last call. Called at each frame, and when there is no frame
    /// to draw.
    pub fn update(launcher: *Launcher) Allocator.Error!void {
        if (launcher.checking) |checking| {
            // The event is the last thing the job sends, and what it points at is the job's.
            if (checking.job.next()) |event| switch (event) {
                .folder => |inspection| try launcher.tookFolder(checking.path, inspection),
                .engine => |answer| try launcher.tookEngine(checking.path, answer),
                .failed => |err| try launcher.report(.{ .no_thread = err }),
            };
            if (checking.job.isOver()) {
                checking.job.destroy();
                launcher.checking = null;
            }
        }
        if (launcher.getting) |*getting| {
            while (getting.job.next()) |event| switch (event) {
                .step => |step| getting.step = step,
                .progress => |progress| getting.progress = progress,
                .added => |added| if (!getting.job.isCanceled()) {
                    if (launcher.useEngine(.managed, added.program, added.version)) |_| try launcher.keep() else |err| try launcher.report(.{ .not_kept = err });
                },
                .failed => |problem| if (!getting.job.isCanceled()) try launcher.report(problem),
            };
            if (getting.job.isOver()) {
                getting.job.destroy();
                launcher.getting = null;
            }
        }
        if (launcher.playing) |playing| {
            while (playing.next()) |event| switch (event) {
                .started => launcher.turn = .started,
                .ended => |ended| {
                    launcher.turn = .ended;
                    if (!ended.success()) try launcher.gameFailed(ended);
                },
                .unstartable => |err| try launcher.report(.{ .game_unstartable = .{ .program = launcher.engine().?.program, .err = err } }),
            };
            if (playing.isOver()) {
                playing.destroy();
                launcher.playing = null;
            }
        }
        if (launcher.left_running) |*pace| if (pace.due(launcher.io) and !isGameHeld(launcher.io, launcher.settings.folder.?.path)) {
            launcher.left_running = null;
            launcher.turn = .ended;
        };
    }

    fn gameFailed(launcher: *Launcher, ended: launch.Ended) Allocator.Error!void {
        const engine_of_game = launcher.game.engine;
        try launcher.report(.{ .game_failed = crash.reason(ended.errors, engine_of_game.program) });
        const notice = &launcher.notice.?;
        notice.report = engine_of_game.report;
        if (ended.log) |log| notice.log = try launcher.notice_memory.allocator().dupe(u8, log);
    }

    fn tookFolder(launcher: *Launcher, path: []const u8, inspection: contract.Inspection) Allocator.Error!void {
        switch (inspection) {
            .installed => |folder| {
                launcher.library.add(.{
                    .game = launcher.game,
                    .folder = folder,
                    .made = false,
                    .engine = if (launcher.engine()) |installed| installed.id else null,
                }) catch |err| return launcher.report(.{ .not_kept = err });
                try launcher.keep();
            },
            .missing => |file| try launcher.report(.{ .file_missing = .{ .folder = path, .file = file } }),
            .no_folder => try launcher.report(.{ .no_folder = path }),
            .unreadable => |err| try launcher.report(.{ .folder_unreadable = .{ .folder = path, .err = err } }),
        }
    }

    fn tookEngine(launcher: *Launcher, path: []const u8, answer: engines.Answer) Allocator.Error!void {
        switch (answer) {
            .version => |version| {
                launcher.useEngine(.external, path, version) catch |err| return launcher.report(.{ .not_kept = err });
                // The player has chosen: the one on its way would take its place.
                launcher.cancelDownload();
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

    /// Picks a new folder that holds the game, and the stand-in.
    fn pickBoth(fixture: *Fixture, name: []const u8) !void {
        try fixture.launcher.pickFolder(try fixture.makeGame(name));
        try fixture.settle();
        try fixture.launcher.pickEngine(fixture.program.path);
        try fixture.settle();
        // Left by the question for its version.
        try fixture.program.tmp.dir.deleteFile(testing.io, "arguments.txt");
    }

    /// Lets the frames pass until the game does something.
    fn waitTurn(fixture: *Fixture) !Launcher.Turn {
        for (0..2000) |_| {
            try fixture.launcher.update();
            if (fixture.launcher.takeTurn()) |turn| return turn;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    /// Lets the frames pass until nothing runs.
    fn settle(fixture: *Fixture) !void {
        for (0..2000) |_| {
            try fixture.launcher.update();
            if (fixture.launcher.canPick() and fixture.launcher.getting == null) return;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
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

test "without an engine the launcher downloads it by itself, and Play uses it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{});
    const launcher = &fixture.launcher;
    launcher.network = network.network();
    try launcher.begin();
    try testing.expect(launcher.getting != null);
    // The player goes on meanwhile.
    try testing.expect(launcher.canPick());
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    const engine = launcher.engine().?;
    try testing.expectEqual(engines.Kind.managed, engine.kind);
    try testing.expectFmt("1.1.0", "{f}", .{engine.version});
    try testing.expect(std.mem.find(u8, engine.program, "stand-in-engine") != null);
    try testing.expect(launcher.canPlay());
    try launcher.play();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    const arguments = try std.fs.path.join(fixture.program.arena(), &.{ std.fs.path.dirname(engine.program).?, "arguments.txt" });
    const given = try Io.Dir.cwd().readFileAlloc(testing.io, arguments, fixture.program.arena(), .unlimited);
    try testing.expect(std.mem.startsWith(u8, given, "--play\n"));

    // It is there at the next start, which asks for nothing.
    fixture.close();
    try fixture.open();
    launcher.network = network.network();
    const asked = network.asked.items.len;
    try launcher.begin();
    try testing.expectEqual(null, launcher.getting);
    try testing.expectEqual(asked, network.asked.items.len);
    try testing.expect(launcher.canPlay());
}

test "a download that fails says why, and can be tried again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    launcher.network = network.network();
    const latest = "https://api.github.com/repos/stand-in/engine/releases/latest";
    try network.put(latest, .{ .fails = error.NoNetwork });
    try launcher.begin();
    try fixture.settle();
    try fixture.expectNotice(.download_failed);
    // The engine can still be picked by hand.
    try testing.expect(launcher.canPick());
    try testing.expect(launcher.canDownload());
    _ = try network.publish(.{ .version = "1.0.2" });
    try launcher.download();
    try fixture.settle();
    try fixture.expectNotice(.release_too_old);
    try testing.expectEqual(null, launcher.engine());
}

test "a download stops when the player cancels it, or picks an engine" {
    for ([_]bool{ false, true }) |picks| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        var network: StandInNetwork = .init();
        defer network.deinit();
        const files = try network.publish(.{});
        try network.put(files.archive, .{ .stays = "the first bytes" });
        const launcher = &fixture.launcher;
        launcher.network = network.network();
        try launcher.download();
        try network.waiting.wait(testing.io);
        try launcher.update();
        try testing.expect(launcher.getting.?.step.? == .downloading);
        try testing.expectEqual(15, launcher.getting.?.progress.?.received);
        if (picks) try launcher.pickEngine(fixture.program.path) else launcher.cancelDownload();
        try fixture.settle();
        try testing.expectEqual(null, launcher.notice);
        if (picks) {
            try testing.expectEqual(engines.Kind.external, launcher.engine().?.kind);
        } else try testing.expectEqual(null, launcher.engine());
    }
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

test "a bad end is explained, with its log set aside and where to report it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/engine.log", .data = "info: first run\n" });
    try fixture.program.reply("play", .{ .stderr = "error: Broken\n", .exit = 1 });
    try launcher.play();
    try fixture.settle();
    const notice = launcher.notice.?;
    try testing.expectEqualStrings("Stand-in Game stopped with an error: Broken", notice.text);
    try testing.expectEqualStrings(stand_in.engine.report, notice.report.?);
    // The next run writes over the game's log, and not over the one set aside.
    const log = try fixture.program.arena().dupe(u8, notice.log.?);
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/engine.log", .data = "info: second run\n" });
    try fixture.program.reply("play", .{});
    try launcher.play();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    const kept = try Io.Dir.cwd().readFileAlloc(testing.io, log, fixture.program.arena(), .unlimited);
    try testing.expect(std.mem.find(u8, kept, "Stand-in Engine 1.1.0-rc.9\n") != null);
    try testing.expect(std.mem.find(u8, kept, "error: Broken\n") != null);
    try testing.expect(std.mem.find(u8, kept, "info: first run\n") != null);
}

test "the window is told when the game starts and when it ends" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try fixture.program.hold();
    try launcher.play();
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    try testing.expectEqual(null, launcher.takeTurn());
    try fixture.program.release();
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
}

test "a launcher opened again knows that the game still runs, until it ends" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try fixture.program.hold();
    try launcher.play();
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    fixture.close();
    try fixture.open();
    try testing.expect(launcher.gameRuns());
    try testing.expect(!launcher.canPlay());
    try testing.expect(!launcher.canPick());
    try launcher.update();
    try testing.expect(launcher.gameRuns());
    // The window that was just opened stays.
    try testing.expectEqual(null, launcher.takeTurn());

    try fixture.program.release();
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
    try testing.expect(launcher.canPlay());
    try testing.expectEqual(null, launcher.notice);
    fixture.close();
    try fixture.open();
    try testing.expect(!launcher.gameRuns());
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
