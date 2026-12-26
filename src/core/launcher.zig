//! What the launcher knows and does, without its window: the engines, the installations, what the
//! player picks, and the game while it runs. The screens show it and call it, and the program calls
//! `update` at each frame.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const downloads = @import("download.zig");
const condition = @import("condition.zig");
const copy = @import("copy.zig");
const engines = @import("engines.zig");
const fetch = @import("fetch.zig");
const fields = @import("field.zig");
const game_settings = @import("game_settings.zig");
const contract = @import("game.zig");
const Game = contract.Game;
const jobs = @import("job.zig");
const crash = @import("crash.zig");
const Entry = @import("data_folder.zig").Entry;
const held = @import("held.zig");
const launch = @import("launch.zig");
const ModList = @import("mod_list.zig").ModList;
const library = @import("library.zig");
const Pace = @import("pace.zig").Pace;
const Problem = @import("problem.zig").Problem;
const Settings = @import("settings.zig").Settings;
const stand_in = @import("stand_in.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;
const Store = @import("store.zig").Store;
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
    /// The settings file of the installation shown. Null without an installation, or when its game
    /// has none.
    game_settings: ?game_settings.File = null,
    /// The mods of the installation shown, once a screen asked for them, and of the others where the
    /// player has changes to apply.
    mod_lists: std.ArrayList(*ModList) = .empty,
    /// What waits for the player to say what becomes of those changes.
    question: ?Question = null,
    /// Whether the player said that the launcher can close.
    close_agreed: bool = false,
    surveying: ?*Survey = null,
    checking: ?struct { job: *Check, path: []const u8, purpose: Purpose } = null,
    copying: ?Copying = null,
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
        /// When the game stopped with an error: the file to read about it, and the page to report it.
        log: ?[]const u8 = null,
        report: ?[]const u8 = null,
    };

    /// The engine that is being downloaded.
    pub const Getting = struct {
        job: *downloads.Download,
        /// The installation it is for, whichever is shown when it ends. Null when there was none.
        id: ?[]const u8,
        /// Null until the job says.
        step: ?downloads.Step = null,
        progress: ?downloads.Progress = null,
    };

    /// What the player asked for that would leave changes to the mods behind.
    pub const Question = enum { play, close };

    pub const Answer = enum {
        /// Apply the changes, then do it.
        apply,
        /// Do it without them. They still wait while the launcher is open.
        without,
        /// Don't do it.
        back,
    };

    /// What the game just did, for the window to step aside and come back.
    pub const Turn = enum { started, ended };

    /// Starts looking at the installations and engines of the list, which `state` waits for.
    /// `settings` and `games` must outlive the launcher. `wake` is called from other threads when
    /// there is something for `update`.
    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake, settings: *Settings, games: []const *const Game) Allocator.Error!Launcher {
        var known: engines.Engines = try .load(gpa, settings, games);
        errdefer known.deinit();
        const installations: library.Library = try .load(gpa, settings, games);
        const left_running = if (settings.folder) |data| isGameHeld(io, data.path) else false;
        var launcher: Launcher = .{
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
        errdefer launcher.library.deinit();
        try launcher.readGameSettings();
        errdefer if (launcher.game_settings) |*file| file.deinit();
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
        for (launcher.mod_lists.items) |list| list.destroy();
        launcher.mod_lists.deinit(launcher.gpa);
        if (launcher.game_settings) |*file| file.deinit();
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

    /// The installation the player selected: Play starts it, and every screen is about it.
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

    /// Whether the player can pick a folder or an engine, or change the list.
    pub fn canPick(launcher: *const Launcher) bool {
        return launcher.checking == null and launcher.copying == null and !launcher.gameRuns();
    }

    /// Not during a download, which would change the engine under the game.
    pub fn canPlay(launcher: *const Launcher) bool {
        const known = launcher.state() orelse return false;
        const installed = launcher.engine() orelse return false;
        return launcher.canPick() and launcher.getting == null and known.allows(.play) and installed.isUsable();
    }

    /// Reads the settings of the installation shown, as its file has them now.
    pub fn readGameSettings(launcher: *Launcher) Allocator.Error!void {
        const installed = launcher.installation();
        const read: ?game_settings.File = if (installed) |shown| if (shown.game.settings) |settings|
            try .open(launcher.gpa, launcher.io, shown.folder, settings.file)
        else
            null else null;
        if (launcher.game_settings) |*file| file.deinit();
        launcher.game_settings = read;
        try launcher.followMods();
    }

    /// The mods of the installation shown. Null until `readMods`, and for a game that has none.
    pub fn mods(launcher: *const Launcher) ?*ModList {
        const installed = launcher.installation() orelse return null;
        return for (launcher.mod_lists.items) |list| {
            if (std.mem.eql(u8, list.id, installed.id)) break list;
        } else null;
    }

    /// Reads the mods of the installation shown again, and the file that says which are on.
    pub fn readMods(launcher: *Launcher) Allocator.Error!void {
        const installed = launcher.installation() orelse return;
        const description = installed.game.mods orelse return;
        try launcher.readGameSettings();
        const list = launcher.mods() orelse list: {
            try launcher.mod_lists.ensureUnusedCapacity(launcher.gpa, 1);
            const list: *ModList = try .create(launcher.gpa, launcher.io, launcher.wake, description, installed.id);
            launcher.mod_lists.appendAssumeCapacity(list);
            break :list list;
        };
        list.refresh(installed.folder) catch |err| switch (err) {
            error.OutOfMemory => |other| return other,
            else => try launcher.report(.{ .no_thread = err }),
        };
    }

    /// Puts the mods shown in the order the game's settings give now.
    fn followMods(launcher: *Launcher) Allocator.Error!void {
        const list = launcher.mods() orelse return;
        const file = if (launcher.game_settings) |*file| file else return;
        if (list.isRead()) try list.follow(&file.document, launcher.engineVersion(launcher.installation()));
    }

    fn engineVersion(launcher: *const Launcher, installed: ?library.Installation) ?engines.Version {
        return if (launcher.engineOf(installed)) |known| known.version else null;
    }

    /// Lets go of the mods of the installations that aren't shown, but for the changes to apply.
    fn forgetMods(launcher: *Launcher) void {
        const shown = launcher.mods();
        var at = launcher.mod_lists.items.len;
        while (at > 0) {
            at -= 1;
            const list = launcher.mod_lists.items[at];
            if (list == shown) continue;
            if (launcher.library.find(list.id) != null and list.hasChanges()) {
                list.rest();
                continue;
            }
            list.destroy();
            _ = launcher.mod_lists.orderedRemove(at);
        }
    }

    /// Writes the changes to the mods of the installation shown in the game's settings, all at once.
    pub fn applyMods(launcher: *Launcher) Allocator.Error!void {
        if (launcher.mods()) |list| _ = try launcher.applyList(list);
    }

    /// Whether the changes of `list` can be written now.
    fn canApply(launcher: *const Launcher, list: *const ModList) bool {
        const installed = launcher.library.find(list.id) orelse return false;
        const known = launcher.stateOf(installed) orelse return false;
        return known.allows(.change_settings) and launcher.copying == null and !launcher.gameRuns();
    }

    /// Returns whether they were written. If not, the player is told why.
    fn applyList(launcher: *Launcher, list: *ModList) Allocator.Error!bool {
        if (!launcher.canApply(list)) return false;
        const installed = launcher.library.find(list.id).?;
        const name = installed.game.settings.?.file;
        const shown = list == launcher.mods();
        var other: ?game_settings.File = if (shown) null else try .open(launcher.gpa, launcher.io, installed.folder, name);
        defer if (other) |*file| file.deinit();
        const file = if (other) |*file| file else &launcher.game_settings.?;
        // The game may have changed the order since: what the player changed goes on top of it.
        try file.refresh(launcher.io);
        try list.follow(&file.document, launcher.engineVersion(installed));
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        file.change(launcher.io, try list.plan(memory.allocator(), &file.document)) catch |err| {
            try launcher.report(.{ .game_settings_not_kept = .{ .file = name, .err = err } });
            return false;
        };
        try list.applied();
        try list.follow(&file.document, launcher.engineVersion(installed));
        if (launcher.notice) |notice| if (notice.kind == .game_settings_not_kept) {
            launcher.notice = null;
        };
        return true;
    }

    /// The installations whose mods have changes that aren't applied, in `arena`.
    pub fn unapplied(launcher: *const Launcher, arena: Allocator) Allocator.Error![]const library.Installation {
        var found: std.ArrayList(library.Installation) = .empty;
        for (launcher.mod_lists.items) |list| if (list.hasChanges()) {
            if (launcher.library.find(list.id)) |installed| try found.append(arena, installed);
        };
        return found.items;
    }

    /// Whether the launcher can close now. When changes to the mods would be lost, the player is asked
    /// first, and `close_agreed` tells when they agreed.
    pub fn askClose(launcher: *Launcher) bool {
        if (launcher.close_agreed) return true;
        for (launcher.mod_lists.items) |list| if (list.hasChanges()) {
            launcher.question = .close;
            return false;
        };
        return true;
    }

    /// Whether `Answer.apply` can be given.
    pub fn canAnswerApply(launcher: *const Launcher) bool {
        for (launcher.mod_lists.items) |list| {
            const asked = launcher.question == .close or list == launcher.mods();
            if (asked and list.hasChanges() and !launcher.canApply(list)) return false;
        }
        return true;
    }

    /// Goes on with what waits in `question`, or not.
    pub fn decide(launcher: *Launcher, given: Answer) Allocator.Error!void {
        const question = launcher.question orelse return;
        launcher.question = null;
        if (given == .back) return;
        if (given == .apply) for (launcher.mod_lists.items) |list| {
            const asked = question == .close or list == launcher.mods();
            // What couldn't be applied is told, and the player decides again.
            if (asked and list.hasChanges() and !try launcher.applyList(list)) return;
        };
        switch (question) {
            .play => try launcher.start(),
            .close => launcher.close_agreed = true,
        }
    }

    /// Whether the player can change the game's settings: the installation's state offers it, their
    /// file could be read, and the game, which writes the whole file as it ends, doesn't run.
    pub fn canSetGame(launcher: *const Launcher) bool {
        const file = launcher.game_settings orelse return false;
        const known = launcher.state() orelse return false;
        return known.allows(.change_settings) and file.unread == null and launcher.copying == null and !launcher.gameRuns();
    }

    /// Changes one of the game's settings in its file. Does nothing while they can't be changed.
    pub fn setGame(launcher: *Launcher, setting: game_settings.Setting, value: fields.Value) Allocator.Error!void {
        if (!launcher.canSetGame()) return;
        const file = &launcher.game_settings.?;
        file.set(launcher.io, setting, value) catch |err| return launcher.report(.{ .game_settings_not_kept = .{ .file = file.name, .err = err } });
        if (launcher.notice) |notice| if (notice.kind == .game_settings_not_kept) {
            launcher.notice = null;
        };
    }

    /// Looks for the game in the folder `path`, and adds it to the installations.
    /// Whether the player needs the engine to be downloaded: there is none, or it can't be used.
    pub fn canDownload(launcher: *const Launcher) bool {
        if (launcher.network == null or launcher.getting != null or launcher.gameRuns()) return false;
        const installed = launcher.engine() orelse return true;
        if (launcher.notice) |notice| if (notice.kind == .game_unstartable) return true;
        // While the launcher hasn't asked the engine yet, it may be fine.
        return installed.answer != null and !installed.isUsable();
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
        launcher.getting = .{ .job = job, .id = if (launcher.installation()) |shown| shown.id else null };
    }

    /// Stops the download. It is over a moment later.
    pub fn cancelDownload(launcher: *Launcher) void {
        if (launcher.getting) |getting| getting.job.cancel();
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

    /// Makes the installation `id` the one the launcher shows. An operation that runs, and the game,
    /// are about the one that is shown, so it stays until they are over.
    pub fn select(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        if (!launcher.canPick()) return;
        launcher.notice = null;
        launcher.library.select(id) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.shownChanged();
        try launcher.keep();
    }

    /// Gives the installation `id` another name.
    pub fn rename(launcher: *Launcher, id: []const u8, name: []const u8) Allocator.Error!void {
        launcher.notice = null;
        launcher.library.rename(id, name) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.keep();
    }

    /// Follows the installation shown, once it is another one or in another folder: the one place for
    /// what the launcher keeps about it.
    fn shownChanged(launcher: *Launcher) Allocator.Error!void {
        if (launcher.installation()) |shown| launcher.game = shown.game;
        launcher.forgetMods();
        // Those the launcher has are read again: the folder may be another one.
        if (launcher.mods() != null) try launcher.readMods() else try launcher.readGameSettings();
    }

    /// Takes the installation `id` off the list, and leaves its files alone.
    pub fn remove(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        if (!launcher.canPick()) return;
        launcher.notice = null;
        launcher.library.remove(id) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.shownChanged();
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

    /// Starts the game, or asks the player first what becomes of changes to its mods. Does nothing
    /// when it can't be played or runs already.
    pub fn play(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canPlay()) return;
        if (launcher.mods()) |list| if (list.hasChanges()) {
            launcher.question = .play;
            return;
        };
        try launcher.start();
    }

    fn start(launcher: *Launcher) Allocator.Error!void {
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
        if (launcher.mods()) |list| {
            // Another engine may refuse other mods.
            const version = launcher.engineVersion(launcher.installation());
            const same = if (version) |now| if (list.version) |then| now.order(then) == .eq else false else list.version == null;
            if (try list.update() or !same) try launcher.followMods();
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
        if (launcher.getting) |*getting| {
            while (getting.job.next()) |event| switch (event) {
                .step => |step| getting.step = step,
                .progress => |progress| getting.progress = progress,
                .added => |added| if (!getting.job.isCanceled()) {
                    const shown = if (launcher.installation()) |installed| installed.id else null;
                    if (launcher.useEngine(.managed, added.program, added.version, getting.id orelse shown)) |_| try launcher.keep() else |err| try launcher.report(.{ .not_kept = err });
                },
                .failed => |problem| if (!getting.job.isCanceled()) try launcher.report(problem),
            };
            if (getting.job.isOver()) {
                getting.job.destroy();
                launcher.getting = null;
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
            while (playing.next()) |event| switch (event) {
                .started => {
                    launcher.turn = .started;
                    try launcher.notePlayed();
                },
                .ended => |ended| {
                    launcher.turn = .ended;
                    if (!ended.success()) try launcher.gameFailed(ended);
                },
                .unstartable => |err| try launcher.report(.{ .game_unstartable = .{ .program = launcher.engine().?.program, .err = err } }),
            };
            if (playing.isOver()) {
                playing.destroy();
                launcher.playing = null;
                try launcher.readGameSettings();
            }
        }
        if (launcher.left_running) |*pace| if (pace.due(launcher.io) and !isGameHeld(launcher.io, launcher.settings.folder.?.path)) {
            launcher.left_running = null;
            launcher.turn = .ended;
            try launcher.readGameSettings();
        };
    }

    /// Keeps which installation was played last. The one shown can't change while its game starts.
    fn notePlayed(launcher: *Launcher) Allocator.Error!void {
        const another = launcher.library.setPlayed(launcher.installation().?.id) catch |err| return launcher.report(.{ .not_kept = err });
        if (another) try launcher.keep();
    }

    fn gameFailed(launcher: *Launcher, ended: launch.Ended) Allocator.Error!void {
        const engine_of_game = launcher.game.engine;
        try launcher.report(.{ .game_failed = crash.reason(ended.errors, engine_of_game.program) });
        const notice = &launcher.notice.?;
        notice.report = engine_of_game.report;
        if (ended.log) |log| notice.log = try launcher.notice_memory.allocator().dupe(u8, log);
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
                try launcher.shownChanged();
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
        try launcher.shownChanged();
        try launcher.library.setCondition(id, .writable);
        try launcher.keep();
    }

    fn tookEngine(launcher: *Launcher, path: []const u8, answer: engines.Answer) Allocator.Error!void {
        switch (answer) {
            .version => |version| {
                launcher.useEngine(.external, path, version, if (launcher.installation()) |shown| shown.id else null) catch |err| return launcher.report(.{ .not_kept = err });
                // The player has chosen: the one on its way would take its place.
                launcher.cancelDownload();
                try launcher.keep();
            },
            .too_old => |version| try launcher.report(.{ .engine_too_old = version }),
            .stranger => try launcher.report(.{ .not_engine = path }),
            .unstartable => |err| try launcher.report(.{ .engine_unstartable = .{ .program = path, .err = err } }),
        }
    }

    /// Adds the engine at `path` to the list, for the installation `id` and for new ones.
    fn useEngine(launcher: *Launcher, kind: engines.Kind, path: []const u8, version: engines.Version, id: ?[]const u8) !void {
        const installed = try launcher.engines.add(launcher.game.engine, kind, path, version);
        try launcher.engines.choose(installed.id);
        if (id) |given| try launcher.library.setEngine(given, installed.id);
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
            const launcher = &fixture.launcher;
            const reading = if (launcher.mods()) |list| list.isBusy() else false;
            if (launcher.canPick() and launcher.surveying == null and launcher.getting == null and !reading) return;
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
    try fixture.restart();
    launcher.network = network.network();
    const asked = network.asked.items.len;
    try launcher.begin();
    try testing.expectEqual(null, launcher.getting);
    try testing.expectEqual(asked, network.asked.items.len);
    try testing.expect(launcher.canPlay());
    try testing.expect(!launcher.canDownload());

    // Its folder went away: the player can have it again.
    try Io.Dir.cwd().deleteTree(testing.io, std.fs.path.dirname(launcher.engine().?.program).?);
    try fixture.restart();
    launcher.network = network.network();
    try fixture.expectState(.no_engine);
    try testing.expect(launcher.canDownload());
    try launcher.download();
    try fixture.settle();
    try testing.expect(launcher.canPlay());
    try testing.expectEqual(1, launcher.engines.items.items.len);
}

test "a download is for the installation shown when it started" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{});
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    // The first installation has an engine of its own, which goes away.
    var gone: stand_in.Program = try .create("engine");
    defer gone.destroy();
    try gone.reply("version", .{ .stdout = "engine 1.1.0-rc.9\n" });
    try launcher.pickFolder(try fixture.makeGame("first"));
    try fixture.settle();
    try launcher.pickEngine(gone.path);
    try fixture.settle();
    const first = try arena.dupe(u8, launcher.installation().?.id);
    try fixture.pickBoth("second");
    const second = try arena.dupe(u8, launcher.installation().?.id);
    try Io.Dir.cwd().deleteFile(testing.io, gone.path);
    try fixture.restart();
    launcher.network = network.network();

    try launcher.select(first);
    try fixture.expectState(.no_engine);
    try launcher.download();
    try testing.expect(launcher.getting != null);
    try launcher.select(second);
    try fixture.settle();
    try testing.expectEqualStrings(second, launcher.installation().?.id);
    try testing.expectEqualStrings(fixture.program.path, launcher.engine().?.program);
    try launcher.select(first);
    try testing.expectEqual(engines.Kind.managed, launcher.engine().?.kind);
    try fixture.expectState(.ready);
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

test "an installation whose folder is gone is located again, or removed from the list" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const other = try fixture.makeGame("other");
    try fixture.pickBoth("other");
    try fixture.pickBoth("game");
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

test "the installation the player selects is the one that is played, and shown at the next start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    try fixture.pickBoth("first");
    const first = try arena.dupe(u8, launcher.installation().?.id);
    try fixture.pickBoth("second");
    const second = try arena.dupe(u8, launcher.installation().?.id);
    try launcher.select(first);
    try fixture.expectState(.ready);

    try fixture.program.hold();
    try launcher.play();
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "--play\n{s}\n", .{launcher.installation().?.folder}), try fixture.program.arguments());
    try testing.expect(std.mem.endsWith(u8, launcher.installation().?.folder, "first"));
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    // The one that is played stays the one shown while the game runs.
    try launcher.select(second);
    try testing.expectEqualStrings(first, launcher.installation().?.id);
    try fixture.program.release();
    try fixture.settle();

    try launcher.select(second);
    try testing.expectEqualStrings(second, launcher.installation().?.id);
    try fixture.restart();
    try testing.expectEqualStrings(first, launcher.installation().?.id);
}

test "a game that didn't start isn't the one played last" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try Io.Dir.cwd().deleteFile(testing.io, fixture.program.path);
    try launcher.play();
    try fixture.settle();
    try fixture.expectNotice(.game_unstartable);
    try testing.expectEqual(null, launcher.settings.file.get("Launcher", "Played"));
}

test "a new name is found again at the next start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try launcher.rename(launcher.installation().?.id, "With mods");
    try testing.expectEqual(null, launcher.notice);
    try fixture.restart();
    try testing.expectEqualStrings("With mods", launcher.installation().?.name);
}

test "a folder that is back where it was is found again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const folder = try fixture.makeGame("game");
    try fixture.pickBoth("game");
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
    try fixture.pickBoth("game");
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
    try fixture.pickBoth("game");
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
    try fixture.pickBoth("game");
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
    try fixture.pickBoth("first");
    try fixture.pickBoth("second");
    try launcher.pickFolder(first);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(2, launcher.library.items.items.len);
    try testing.expectEqualStrings(first, launcher.installation().?.folder);
    try testing.expect(launcher.canPlay());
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
    // The stand-in, asked for its version, was held as well.
    try fixture.settle();
    try testing.expect(launcher.canPlay());
    try testing.expectEqual(null, launcher.notice);
    fixture.close();
    try fixture.open();
    try testing.expect(!launcher.gameRuns());
}

test "the game's settings are changed in the folder of the installation shown" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try testing.expect(!launcher.canSetGame());
    try fixture.pickBoth("first");
    try launcher.setGame(stand_in.music, .{ .range = 64 });
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqualStrings("[Sound]\r\nMusic=64\r\n", try files.readFileAlloc(testing.io, "first/game.ini", fixture.program.arena(), .unlimited));

    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expectEqual(80, stand_in.music.read(&launcher.game_settings.?.document).range);
    try launcher.setGame(stand_in.music, .{ .range = 0 });
    try testing.expectEqualStrings("[Sound]\r\nMusic=64\r\n", try files.readFileAlloc(testing.io, "first/game.ini", fixture.program.arena(), .unlimited));
    fixture.close();
    try fixture.open();
    try testing.expect(!launcher.canSetGame());
    try testing.expectEqual(0, stand_in.music.read(&launcher.game_settings.?.document).range);
    try fixture.settle();
    try testing.expect(launcher.canSetGame());
    // Another one picked in the list.
    const second = launcher.installation().?.id;
    try launcher.select(launcher.library.items.items[0].id);
    try testing.expectEqual(64, stand_in.music.read(&launcher.game_settings.?.document).range);
    try launcher.select(second);
    try testing.expectEqual(0, stand_in.music.read(&launcher.game_settings.?.document).range);
    // Off the list, it leaves the other one shown, then none.
    try launcher.remove(launcher.installation().?.id);
    try testing.expectEqual(64, stand_in.music.read(&launcher.game_settings.?.document).range);
    try launcher.remove(launcher.installation().?.id);
    try testing.expectEqual(null, launcher.game_settings);
}

test "no settings file is made in a folder that doesn't hold the game any more" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    try fixture.pickBoth("game");
    try fixture.program.tmp.dir.deleteFile(testing.io, "game/game.dat");
    try fixture.restart();
    try fixture.expectState(.not_found);
    try testing.expect(!fixture.launcher.canSetGame());
    try fixture.launcher.setGame(stand_in.music, .{ .range = 1 });
    try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "game/game.ini", .{}));
}

test "the game's settings are read-only while it runs, and read again when it ends" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try launcher.setGame(stand_in.music, .{ .range = 64 });
    try fixture.program.hold();
    try launcher.play();
    // From the moment it is asked to start.
    try testing.expect(!launcher.canSetGame());
    try launcher.setGame(stand_in.music, .{ .range = 1 });
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    // The game changes one itself.
    try files.writeFile(testing.io, .{ .sub_path = "game/game.ini", .data = "[Sound]\r\nMusic=64\r\nLoud=3\r\n" });
    // A launcher opened in the meantime keeps to it too.
    fixture.close();
    try fixture.open();
    try testing.expect(!launcher.canSetGame());
    try files.writeFile(testing.io, .{ .sub_path = "game/game.ini", .data = "[Sound]\r\nMusic=64\r\nLoud=5\r\n" });
    try fixture.program.release();
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
    try testing.expectEqual(5, stand_in.loud.read(&launcher.game_settings.?.document).range);

    // And so does the one that started it.
    try fixture.settle();
    try fixture.program.reply("play", .{});
    try launcher.play();
    try files.writeFile(testing.io, .{ .sub_path = "game/game.ini", .data = "[Sound]\r\nLoud=7\r\n" });
    try fixture.settle();
    try testing.expectEqual(7, stand_in.loud.read(&launcher.game_settings.?.document).range);
    try testing.expect(launcher.canSetGame());
}

test "changes to the mods wait, and are written at once" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("first");
    for ([_][]const u8{ "first/MODS/one", "first/MODS/two" }) |name| try files.createDirPath(testing.io, name);
    try files.writeFile(testing.io, .{ .sub_path = "first/game.ini", .data = "[Sound]\r\nMusic=64\r\n" });
    try testing.expectEqual(null, launcher.mods());
    try launcher.readMods();
    try fixture.settle();
    try launcher.mods().?.toggle("one");
    try launcher.mods().?.moveTo("two", "one");

    // Another installation, and back.
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expectEqual(null, launcher.mods());
    try testing.expectEqual(1, (try launcher.unapplied(fixture.program.arena())).len);
    try launcher.select(launcher.library.items.items[0].id);
    try fixture.settle();
    try testing.expect(launcher.mods().?.hasChanges());
    try testing.expectEqualStrings("[Sound]\r\nMusic=64\r\n", try files.readFileAlloc(testing.io, "first/game.ini", fixture.program.arena(), .unlimited));

    // What the game or its own screen wrote meanwhile is kept.
    try files.writeFile(testing.io, .{ .sub_path = "first/game.ini", .data = "[Sound]\r\nMusic=3\r\n" });
    try launcher.applyMods();
    try testing.expect(!launcher.mods().?.hasChanges());
    try testing.expectEqualStrings("[Sound]\r\nMusic=3\r\n[Mods]\r\ntwo=1\r\none=0\r\n", try files.readFileAlloc(testing.io, "first/game.ini", fixture.program.arena(), .unlimited));
    try testing.expect(launcher.askClose());

    // Off the list, its changes go with it.
    try launcher.mods().?.toggle("two");
    try testing.expect(!launcher.askClose());
    try launcher.remove(launcher.installation().?.id);
    try testing.expect(launcher.askClose());
}

test "the player says what becomes of changes to the mods before playing or closing" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try files.createDirPath(testing.io, "game/mods/one");
    try launcher.readMods();
    try fixture.settle();
    try launcher.mods().?.toggle("one");
    try fixture.program.reply("play", .{});

    try launcher.play();
    try testing.expectEqual(.play, launcher.question.?);
    try testing.expect(!launcher.gameRuns());
    try launcher.decide(.back);
    try testing.expectEqual(null, launcher.question);
    try testing.expect(!launcher.gameRuns());

    try launcher.play();
    try launcher.decide(.without);
    try testing.expect(launcher.gameRuns());
    // The game writes the file as it ends, so nothing is applied before that.
    try testing.expect(!launcher.askClose());
    try testing.expect(!launcher.canAnswerApply());
    try launcher.decide(.back);
    try launcher.applyMods();
    try testing.expect(launcher.mods().?.hasChanges());
    try fixture.settle();
    try testing.expect(launcher.mods().?.hasChanges());

    // It can't be written: the launcher doesn't go on.
    try files.createDir(testing.io, "game/game.ini", .default_dir);
    try testing.expect(!launcher.askClose());
    try launcher.decide(.apply);
    try testing.expect(!launcher.close_agreed);
    try testing.expect(launcher.mods().?.hasChanges());
    try files.deleteDir(testing.io, "game/game.ini");

    try launcher.play();
    try launcher.decide(.apply);
    try testing.expect(launcher.gameRuns());
    try testing.expectEqualStrings("[Mods]\r\none=0\r\n", try files.readFileAlloc(testing.io, "game/game.ini", fixture.program.arena(), .unlimited));
    try fixture.settle();
    try launcher.mods().?.toggle("one");
    try testing.expect(!launcher.askClose());
    try launcher.decide(.without);
    try testing.expect(launcher.close_agreed);
}

test "a change of the game's settings that isn't saved is told" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    // A folder takes the file's place after the file was read.
    try files.createDir(testing.io, "game/game.ini", .default_dir);
    try launcher.setGame(stand_in.music, .{ .range = 64 });
    try fixture.expectNotice(.game_settings_not_kept);
    try testing.expect(!launcher.canSetGame());
    try files.deleteDir(testing.io, "game/game.ini");
    try launcher.readGameSettings();
    try launcher.setGame(stand_in.music, .{ .range = 64 });
    try testing.expectEqual(null, launcher.notice);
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
