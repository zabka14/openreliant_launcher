//! What the launcher knows and does, without its window: the engines, the installations, what the
//! player picks, and the game while it runs. The screens show it and call it, and the program calls
//! `update` at each frame.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const archives = @import("archive.zig");
const besides = @import("beside.zig");
const Discs = @import("discs.zig").Discs;
const downloads = @import("download.zig");
const Completion = @import("completion.zig").Completion;
const drive_list = @import("drives.zig");
const Drive = drive_list.Drive;
const Drives = drive_list.Drives;
const condition = @import("condition.zig");
const disk = @import("disk.zig");
const copy = @import("copy.zig");
const deletion = @import("delete.zig");
const destinations = @import("destination.zig");
const desktop = @import("desktop.zig");
const engines = @import("engines.zig");
const fetch = @import("fetch.zig");
const game_settings = @import("game_settings.zig");
const contract = @import("game.zig");
const Game = contract.Game;
const jobs = @import("job.zig");
const crash = @import("crash.zig");
const DataFolder = @import("data_folder.zig").DataFolder;
const Entry = @import("data_folder.zig").Entry;
const Flow = @import("flow.zig").Flow;
const held = @import("held.zig");
const installs = @import("install.zig");
const launch = @import("launch.zig");
const leftovers = @import("leftovers.zig");
const hog = @import("hog.zig");
const mark = @import("mark.zig");
const mod_change = @import("mod_change.zig");
const catalogues = @import("catalogue.zig");
const ModCatalogue = @import("mod_catalogue.zig").ModCatalogue;
const repository_list = @import("repository_list.zig");
const Mod = @import("mods.zig").Mod;
const ModDescription = @import("mods.zig").Description;
const mod_place = @import("mod_place.zig");
const ModList = @import("mod_list.zig").ModList;
const library = @import("library.zig");
const Log = @import("log.zig").Log;
const listings = @import("listing.zig");
const launch_options = @import("launch_options.zig");
const Pace = @import("pace.zig").Pace;
const paths = @import("paths.zig");
const typed = @import("words.zig");
const Problem = @import("problem.zig").Problem;
const Settings = @import("settings.zig").Settings;
const Sheet = @import("sheet.zig").Sheet;
const Target = @import("releases.zig").Target;
const Value = @import("field.zig").Value;
const stand_in = @import("stand_in.zig");
const strings = @import("strings.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;
const stand_in_archive = @import("stand_in_archive.zig");
const stores = @import("store.zig");
const Store = stores.Store;
const State = @import("state.zig").State;
const own_update = @import("own_update.zig");
const OwnUpdate = own_update.OwnUpdate;
const Preferences = @import("preferences.zig").Preferences;
const updates = @import("updates.zig");
const Release = @import("releases.zig").Release;
const releases = @import("releases.zig");

/// The file in the folder of logs that takes what the engine writes to its standard error.
const errors_name = "game-errors.txt";

/// Looking at what the player picked, apart from the interface: a folder may be on a slow disk, and
/// a program takes its time to answer.
const Check = jobs.Job(union(enum) {
    folder: Looked,
    engine: engines.Answer,
    place: struct { path: []const u8, found: destinations.Found },
    prepared: destinations.Ready,
    completable: Completable,
    /// The file is an archive, which is being checked and unpacked.
    unpacking,
    archive: stores.Outcome,
    archive_failed: anyerror,
    /// What came of comparing the archive that was added with its official release, after `archive`.
    official: Official,
    failed: anyerror,
}, void);

/// An archive the player gave, compared with the checksums its release publishes.
const Official = struct {
    version: engines.Version,
    verdict: union(enum) {
        matches,
        differs,
        /// It couldn't be compared, for this reason. Null when the release has no checksum for it.
        uncompared: ?anyerror,
    },
};

const Looked = struct {
    inspection: contract.Inspection,
    /// What the folder that holds the game is like. Null when none does.
    condition: ?condition.Condition,
    /// Whether it says that what it holds isn't whole (`mark.zig`).
    unfinished: bool = false,
    origin: ?disk.Origin = null,
    /// The media whose part it lacks.
    missing: contract.MediaSet = .empty,
    /// The engine that comes with that game.
    beside: ?besides.Beside,
};

/// Whether something can be added to the game in a folder now.
const Completable = union(enum) {
    yes,
    /// Both in bytes.
    no_room: struct { needed: u64, free: u64 },
    unwritable: anyerror,
    /// The game isn't there.
    absent,
};

/// What a check is for.
const Purpose = union(enum) {
    /// A folder for a new installation.
    add,
    /// The folder where the installation with this id is now.
    locate: []const u8,
    engine,
    /// A folder to install the game in.
    place: struct { chosen: bool },
    /// The folder to install the game in, from these media, right after.
    install: contract.Request,
    /// The folder of the installation with this id, to add what the request asks for right after.
    complete: struct { id: []const u8, request: contract.Request },
};

/// Looking at every installation and engine of the list as the launcher starts, since they may have
/// changed.
const Survey = jobs.Job(union(enum) {
    folder: struct { id: []const u8, path: []const u8, condition: condition.Condition, unfinished: bool, origin: ?disk.Origin, missing: contract.MediaSet },
    engine: struct { id: []const u8, answer: engines.Answer },
    /// What a launcher that was stopped left in the mods of this installation is right again.
    mended: []const u8,
    /// This mod of the installation `id` is in place, and the game's settings have to say where it comes
    /// from. The work waits until they do.
    origin: struct { id: []const u8, origin: mod_place.Origin },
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
    /// Adding a mod to the installation shown, or removing one.
    changing_mods: ?ChangingMods = null,
    /// What the repositories of the game shown offer.
    catalogue: ModCatalogue,
    /// Whether `begin` was called: without it, nothing is asked of the network by itself.
    begun: bool = false,
    /// Whether `stop` was called.
    stopped: bool = false,
    /// The ids of the mods of the catalogue that are to be installed after the one that is.
    mods_due: std.ArrayList([]const u8) = .empty,
    /// What waits for the player to say what becomes of those changes.
    question: ?Question = null,
    /// Whether the player said that the launcher can close.
    close_agreed: bool = false,
    surveying: ?*Survey = null,
    checking: ?Checking = null,
    copying: ?Copying = null,
    deleting: ?Deleting = null,
    /// What copies and additions to a game left when they were stopped with the launcher, while it is
    /// deleted.
    cleaning: std.ArrayList(Cleaning) = .empty,
    /// Files and folders that the launcher must never delete, whatever its settings say: the program
    /// gives those of the user and its own. The launcher adds the ones it knows (`keptPlaces`).
    guarded: []const []const u8 = &.{},
    /// The folder that installs go in unless the player chooses another: the program gives `Games` in
    /// the user's home. Null for `games/` in the data folder.
    games_folder: ?[]const u8 = null,
    /// The shortcut on the desktop offered once an install has succeeded. The program gives its maker.
    shortcut: desktop.Shortcut = .{},
    /// Starts the game when the launcher opens, as StartGame does, without changing the preference:
    /// the program sets it for `--play`, which the shortcut gives.
    plays_at_start: bool = false,
    /// The game that Play started. `gameRuns` says whether one runs.
    playing: ?*launch.Launch = null,
    /// Where engines are downloaded from. The program sets it; without it nothing is downloaded.
    network: ?fetch.Network = null,
    /// What went on, for the player to look at or to report. The program sets it.
    log: ?*const Log = null,
    /// The version of this system. The program sets it.
    system: ?u32 = null,
    getting: ?Getting = null,
    /// Looking for a newer engine. The player goes on meanwhile.
    looking: ?struct { job: *updates.Look, prereleases: bool } = null,
    news: updates.News,
    /// A newer version of the launcher itself.
    own: OwnUpdate,
    /// Whether newer versions are to be looked for once nothing is on its way: the player just let
    /// the launcher do so, or wants other releases.
    look_due: bool = false,
    /// Whether an update may still be installed without a click: once for each answer.
    automatic_due: bool = false,
    /// Whether the versions that aren't kept are still to be removed.
    tidy_due: bool = false,
    /// Removing versions of the engine: those the player asked for, or those that aren't kept.
    removing: ?struct { job: *stores.Removal, asked: bool } = null,
    /// What the engine was asked to list, until `closeListing`.
    listing: ?Listing = null,
    /// What the player gave to install the game from.
    discs: Discs,
    /// What the player gave to add to the installation shown.
    completion: Completion,
    /// The discs in the machine's drives. The program gives it the system's.
    drives: Drives,
    /// Whether the player prepares an install, so that the launcher looks in the drives. The window sets
    /// it.
    preparing: bool = false,
    /// The same, while the player chooses what to add to the installation shown.
    adding: bool = false,
    /// Where the game goes. Null until the launcher has a folder to propose, or the player chose one.
    destination: ?Destination = null,
    destination_memory: std.heap.ArenaAllocator,
    /// Whether the player asked for an install that waits for something on its way, such as the engine.
    /// It starts by itself.
    install_waits: bool = false,
    /// The engine that came with the installation just added, until the player says whether to use it:
    /// `useBeside` or `manageEngine`. The installation is played as any other meanwhile.
    beside: ?besides.Beside = null,
    beside_memory: std.heap.ArenaAllocator,
    /// Whether the player asked for an engine that the launcher looks after, which is still to be
    /// downloaded.
    managed_due: bool = false,
    /// The version the player chose for the next install, which the installation then stays on. Null when
    /// it follows updates, or has the player's own copy. The settings don't keep it.
    install_version: ?engines.Version = null,
    /// Whether the player chose that it follows updates, which then holds for an installation that stays on
    /// a version too.
    install_follows: bool = false,
    /// The install that runs, or the last one that did.
    installing: ?Installing = null,
    /// The id of the installation whose install starts again by itself, once its discs and its folder
    /// were looked at.
    resuming: ?[]const u8 = null,
    /// Set while a game that an earlier run of the launcher started goes on. How it ends isn't known.
    left_running: ?Pace = null,
    /// Set while an install that an earlier run of the launcher started goes on: where the system
    /// doesn't stop it with the launcher, on Linux and macOS. Nothing may write in its folder until it ends.
    left_installing: ?Pace = null,
    turn: ?Turn = null,
    /// Set while the game is about to start as the launcher opens, without a click on Play.
    starting: ?Starting = null,
    /// How long the player has to stop that, once everything is in order.
    start_delay: Io.Duration = .fromSeconds(3),
    notice: ?Notice = null,
    notice_memory: std.heap.ArenaAllocator,

    /// The folder to install the game in.
    pub const Destination = struct {
        path: []const u8,
        /// Whether the player chose it, and not the launcher.
        chosen: bool,
        found: destinations.Found,
    };

    /// An install, or a completion, from its start until the next one.
    pub const Installing = struct {
        /// Its memory holds what `flow` points at, so it is kept once it is over.
        job: *installs.Install,
        flow: Flow,
        /// The installation it makes, or adds to.
        id: []const u8,
        folder: []const u8,
        /// Whether it adds to a game that is installed.
        completes: bool = false,
        /// The id under which the settings name a folder it made, until that is gone.
        noted: ?[]const u8 = null,
        /// Whether that folder couldn't be removed.
        left: bool = false,
        /// The name and version of the engine that installs it.
        engine: []const u8,
        /// Whether the installer has stopped, and nothing uses the folder or the engine any more.
        over: bool = false,
    };

    /// A mod on its way in or out of a game's folder.
    pub const ChangingMods = struct {
        job: *mod_change.Change,
        /// The installation it is for.
        id: []const u8,
        what: union(enum) {
            /// From this file or folder.
            adding: []const u8,
            removing: []const u8,
            /// The mod of the catalogue that is called this.
            getting: []const u8,

            /// Whether it can be stopped, and leaves nothing then.
            pub fn canStop(what: @This()) bool {
                return what != .removing;
            }
        },
        progress: ?mod_change.Progress = null,
        /// The mod that is there already, while the player is asked whether to replace it.
        asking: ?[]const u8 = null,
    };

    /// What stops, unfinished, when the launcher closes.
    pub const Unfinished = enum { install, complete, copy, delete, mod, archive, download };

    /// What the player picked, while the launcher looks at it.
    pub const Checking = struct {
        job: *Check,
        path: []const u8,
        purpose: Purpose,
        /// Whether it is an archive of the engine, on its way to the store.
        unpacking: bool = false,
        since: Io.Timestamp,

        /// How long a look goes on before the player is offered to stop it. Most are over at once.
        const patience: Io.Duration = .fromSeconds(1);

        /// Whether an install or a completion starts after it, which may read the drives.
        fn startsInstaller(checking: *const Checking) bool {
            return checking.purpose == .install or checking.purpose == .complete;
        }
    };

    /// The game of an installation while it is copied.
    pub const Copying = struct {
        job: *copy.Copy,
        /// The installation that is copied.
        id: []const u8,
        purpose: CopyPurpose,
        /// The folder the copy goes in.
        parent: []const u8,
        /// Null until the files are counted.
        progress: ?copy.Progress = null,
        /// The id under which the settings name the copy's folder until it is whole or removed.
        noted: ?[]const u8 = null,
        /// Whether that folder couldn't be removed.
        left: bool = false,
    };

    pub const CopyPurpose = enum {
        /// The installation is in the copy from then on.
        move,
        /// The copy is another installation.
        duplicate,
    };

    /// The files of an installation while they are deleted.
    pub const Deleting = struct {
        job: *deletion.Delete,
        id: []const u8,
        folder: []const u8,
        /// Whether the installation was incomplete before.
        incomplete: bool,
    };

    const Cleaning = struct { job: *deletion.Delete, left: leftovers.Leftover };

    /// The last thing that went wrong.
    pub const Notice = struct {
        kind: std.meta.Tag(Problem),
        /// The title of the screen that tells it. Null for one that doesn't stop the player, which is told
        /// on the screen they are on.
        title: ?[]const u8,
        text: []const u8,
        /// What the installer said of it, in its own words.
        said: ?[]const u8 = null,
        /// The file to read about it, and the page to report it.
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
        /// Whether the player asked for it. The launcher started it by itself otherwise.
        asked: bool = true,
        /// Whether GitHub is asked for pre-releases too, if it is.
        prereleases: bool,
        /// The version an installation stays on, when that one is downloaded and not the latest: the
        /// version in use stays as it is.
        version: ?engines.Version = null,
        /// Whether the engine got a new version.
        updated: bool = false,
    };

    /// The start of the game as the launcher opens.
    pub const Starting = struct {
        /// When it starts. Null until the launcher has looked whether everything is in order.
        at: ?Io.Timestamp = null,
    };

    /// A question to the engine, then its answer.
    pub const Listing = struct {
        job: *listings.Listing,
        what: *const listings.Description,
        /// Both null until it is over.
        answer: ?listings.Answer = null,
        failed: ?anyerror = null,

        fn runs(listing: Listing) bool {
            return listing.answer == null and listing.failed == null;
        }
    };

    /// What the player asked for that would leave changes to the mods behind.
    pub const Question = enum { play, close, remove };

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
        var installations: library.Library = try .load(gpa, settings, games);
        errdefer installations.deinit();
        const game = if (installations.current()) |shown| shown.game else games[0];
        var discs: Discs = try .init(gpa, io, wake, game);
        errdefer discs.deinit();
        var completion: Completion = try .init(gpa, io, wake, game);
        errdefer completion.deinit();
        const left_running = if (settings.folder) |data| isGameHeld(io, data.path) else false;
        var launcher: Launcher = .{
            .gpa = gpa,
            .io = io,
            .wake = wake,
            .settings = settings,
            .game = game,
            .engines = known,
            .library = installations,
            .left_running = if (left_running) .{} else null,
            .left_installing = if (settings.folder) |data| if (isHeldIn(io, data.path, .installing)) .{} else null else null,
            .discs = discs,
            .completion = completion,
            .drives = .init(gpa, io, wake, game),
            .destination_memory = .init(gpa),
            .beside_memory = .init(gpa),
            .notice_memory = .init(gpa),
            .news = .init(gpa),
            .own = .init(gpa),
            .catalogue = .init(gpa, io, wake),
        };
        try launcher.readGameSettings();
        errdefer if (launcher.game_settings) |*file| file.deinit();
        errdefer launcher.catalogue.deinit();
        try launcher.startSurvey();
        return launcher;
    }

    /// Stops what changes the games, the store and the settings, and waits for it however long that
    /// takes: what it did by then is kept. The rest only reads, and `deinit` stops it. That may wait
    /// for a call to the system that can't be stopped, such as a search for a server on Windows, which
    /// the program doesn't have to wait for once this has returned.
    pub fn stop(launcher: *Launcher) void {
        if (launcher.stopped) return;
        launcher.stopped = true;
        // The installer stops with the launcher. The installation keeps its mark, and what was copied.
        launcher.cancelInstall();
        while (launcher.installRuns()) {
            launcher.followInstall(&launcher.installing.?) catch {};
            launcher.io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
        launcher.forgetInstall();
        // It may be putting the mods right.
        if (launcher.surveying) |surveying| surveying.destroy();
        launcher.surveying = null;
        // An archive on its way to the store gets there or goes. Comparing it with its release after that
        // only reads.
        if (launcher.checking) |*checking| {
            checking.job.cancel();
            var importing = checking.unpacking;
            while (checking.job.next()) |event| switch (event) {
                .unpacking => importing = true,
                .archive, .archive_failed => importing = false,
                else => {},
            };
            while (importing and !checking.job.isOver()) launcher.io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
        // A copy that isn't whole is removed.
        launcher.finish("copying", followCopy);
        // One that isn't over leaves the installation incomplete.
        launcher.finish("deleting", followDelete);
        // A mod that isn't in place yet leaves nothing.
        launcher.forgetDue();
        launcher.finish("changing_mods", followModChange);
        // The settings don't keep a version whose files are gone by now.
        launcher.finish("removing", followRemoval);
    }

    /// A game that runs goes on.
    pub fn deinit(launcher: *Launcher) void {
        launcher.stop();
        if (launcher.checking) |checking| checking.job.destroy();
        for (launcher.cleaning.items) |cleaning| cleaning.job.destroy();
        launcher.cleaning.deinit(launcher.gpa);
        launcher.shortcut.deinit(launcher.gpa);
        if (launcher.playing) |playing| playing.destroy();
        launcher.mods_due.deinit(launcher.gpa);
        launcher.catalogue.deinit();
        if (launcher.listing) |listing| listing.job.destroy();
        for (launcher.mod_lists.items) |list| list.destroy();
        launcher.mod_lists.deinit(launcher.gpa);
        if (launcher.game_settings) |*file| file.deinit();
        if (launcher.getting) |getting| getting.job.destroy();
        launcher.drives.deinit();
        if (launcher.looking) |looking| looking.job.destroy();
        launcher.news.deinit();
        launcher.own.deinit();
        launcher.discs.deinit();
        launcher.completion.deinit();
        launcher.library.deinit();
        launcher.engines.deinit();
        launcher.destination_memory.deinit();
        launcher.beside_memory.deinit();
        launcher.notice_memory.deinit();
        launcher.* = undefined;
    }

    /// Has the job in `field` stop, and waits until `follow` has seen it to its end: what it did by then is
    /// kept.
    fn finish(launcher: *Launcher, comptime field: []const u8, comptime follow: fn (*Launcher) Allocator.Error!void) void {
        if (@field(launcher, field)) |running| running.job.cancel();
        while (@field(launcher, field) != null) {
            follow(launcher) catch {};
            launcher.io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
    }

    /// What the launcher does by itself when it opens: it deletes what copies and
    /// additions to a game left, and starts the game if the player wants that. If the player lets it go on
    /// the network, it looks for a newer version of itself, gets the engine when it has none, and looks for
    /// a newer one otherwise.
    pub fn begin(launcher: *Launcher) Allocator.Error!void {
        launcher.begun = true;
        try launcher.cleanLeftovers();
        const chosen = launcher.preferences();
        // One that an earlier launcher started may still run.
        if ((chosen.start_game or launcher.plays_at_start) and launcher.installation() != null and !launcher.gameRuns()) launcher.starting = .{};
        if (!chosen.check_updates) return;
        try launcher.lookForLauncher();
        // A version that an installation stays on is had again only when the player asks.
        if (launcher.engine() == null and launcher.pinnedVersion() == null) {
            // One that this system can't run is for the player to ask for.
            if (launcher.newerSystem() != null) return;
            try launcher.download();
            launcher.unasked();
        } else try launcher.lookForUpdates();
    }

    /// The system that the engine needs, when this one is too old for it.
    pub fn newerSystem(launcher: *const Launcher) ?[]const u8 {
        return launcher.game.engine.newerSystem(launcher.system);
    }

    /// Notes that the launcher started the download by itself.
    fn unasked(launcher: *Launcher) void {
        if (launcher.getting) |*getting| getting.asked = false;
    }

    /// Changes one of the preferences, which holds at once.
    pub fn setPreference(launcher: *Launcher, name: Preferences.Name, value: Value) Allocator.Error!void {
        if (launcher.notice) |notice| if (notice.kind == .not_kept) {
            launcher.notice = null;
        };
        Preferences.set(launcher.settings, name, value) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.keep();
        switch (name) {
            .check_updates => {
                launcher.look_due = value.toggle;
                if (!value.toggle) {
                    launcher.automatic_due = false;
                    if (launcher.getting) |getting| if (!getting.asked) launcher.cancelDownload();
                    if (launcher.looking) |looking| looking.job.cancel();
                    if (launcher.own.looking) |job| job.cancel();
                    try launcher.catalogue.stopLooking();
                }
            },
            .prereleases => launcher.look_due = true,
            .automatic_updates, .older_versions, .while_playing, .start_game => {},
        }
    }

    /// Goes on with the start of the game that `begin` asked for, once. Whatever isn't in order ends
    /// it, and leaves the player in the launcher, which says what it is.
    fn goOnStarting(launcher: *Launcher) Allocator.Error!void {
        const starting = launcher.starting orelse return;
        // The player has something to answer first: which engine plays the game, or where a disc is.
        if (launcher.beside != null or launcher.installRuns()) {
            launcher.starting = null;
            return;
        }
        const known = launcher.state() orelse {
            if (launcher.surveying == null) launcher.starting = null;
            return;
        };
        if (known.needsCare() or launcher.notice != null) {
            launcher.starting = null;
            return;
        }
        if (!launcher.canPlay()) {
            // An update that the launcher installs by itself, and what it removes after, end by themselves.
            const updates_engine = if (launcher.getting) |getting| !getting.asked else if (launcher.removing) |removing| !removing.asked else false;
            launcher.starting = if (updates_engine) .{} else null;
            return;
        }
        const now: Io.Timestamp = .now(launcher.io, .awake);
        const at = starting.at orelse at: {
            launcher.starting = .{ .at = now.addDuration(launcher.start_delay) };
            break :at launcher.starting.?.at.?;
        };
        if (now.nanoseconds >= at.nanoseconds) try launcher.startNow();
    }

    /// Starts the game without waiting any longer.
    pub fn startNow(launcher: *Launcher) Allocator.Error!void {
        launcher.starting = null;
        try launcher.play();
    }

    /// Leaves the player in the launcher. The game starts by itself again the next time it opens.
    pub fn cancelStart(launcher: *Launcher) void {
        launcher.starting = null;
    }

    /// How many seconds are left before the game starts by itself, at least one. Null when it doesn't,
    /// or while the launcher looks whether everything is in order.
    pub fn secondsToStart(launcher: *const Launcher) ?u32 {
        const at = (launcher.starting orelse return null).at orelse return null;
        const left = Io.Timestamp.now(launcher.io, .awake).durationTo(at).nanoseconds;
        return @intCast(@max(1, @divFloor(left + std.time.ns_per_s - 1, std.time.ns_per_s)));
    }

    /// Whether the player can have GitHub asked for a newer launcher.
    pub fn canLookForLauncher(launcher: *const Launcher) bool {
        return launcher.network != null and launcher.own.looking == null and !launcher.own.answered;
    }

    /// Looks for a newer launcher, apart from all the rest. `own` tells what was found.
    pub fn lookForLauncher(launcher: *Launcher) Allocator.Error!void {
        const network = launcher.network orelse return;
        try launcher.own.look(launcher.io, launcher.wake, network, launcher.settings.folder);
    }

    /// What the player chose for the launcher itself.
    pub fn preferences(launcher: *const Launcher) Preferences {
        return .of(launcher.settings);
    }

    /// The installation the player selected: Play starts it, and every screen is about it.
    pub fn installation(launcher: *const Launcher) ?library.Installation {
        return launcher.library.current();
    }

    /// The engine that Play starts.
    pub fn engine(launcher: *const Launcher) ?engines.Installed {
        return launcher.engineOf(launcher.installation());
    }

    /// The engine that plays an installation, or would play one that isn't there yet: the one place
    /// that knows. The player may have chosen an external one for it, or had it stay on a version.
    /// Otherwise it follows the managed version in use, whichever that was when it was added.
    pub fn engineOf(launcher: *const Launcher, installed: ?library.Installation) ?engines.Installed {
        const list = &launcher.engines;
        // A version that is gone leaves the installation without an engine too.
        if (installed) |given| if (given.pinned) |version| return list.at(given.game.engine, version);
        if (installed) |given| if (given.engine) |id| {
            // One that is gone leaves the installation without an engine.
            const own = list.find(id) orelse return null;
            if (own.kind == .external) return own;
        };
        const chosen = if (list.chosen) |id| list.find(id) else null;
        if (installed == null) if (chosen) |external| if (external.kind == .external) return external;
        return list.inUse(if (installed) |given| given.game.engine else launcher.game.engine) orelse chosen;
    }

    /// The version that the installation shown stays on. Null when it follows updates.
    pub fn pinnedVersion(launcher: *const Launcher) ?engines.Version {
        return if (launcher.installation()) |shown| shown.pinned else null;
    }

    /// The managed versions that an installation can stay on, the latest first. In `arena`.
    pub fn keptVersions(launcher: *const Launcher, arena: Allocator) Allocator.Error![]const engines.Installed {
        var found: std.ArrayList(engines.Installed) = .empty;
        for (launcher.engines.items.items) |installed| {
            if (installed.engine == launcher.game.engine and installed.kind == .managed and installed.isUsable()) try found.append(arena, installed);
        }
        std.mem.sort(engines.Installed, found.items, {}, struct {
            fn isLater(_: void, a: engines.Installed, b: engines.Installed) bool {
                return a.version.order(b.version) == .gt;
            }
        }.isLater);
        return found.items;
    }

    /// Has the installation shown stay on `version`, one of `keptVersions`: neither an update nor going back
    /// changes it, and the version isn't tidied away. `manageEngine` has it follow updates again.
    pub fn stayOn(launcher: *Launcher, version: engines.Version) Allocator.Error!void {
        if (!launcher.canPick()) return;
        const shown = launcher.installation() orelse return;
        const installed = launcher.engines.at(shown.game.engine, version) orelse return;
        if (!installed.isUsable()) return;
        launcher.beside = null;
        launcher.managed_due = false;
        launcher.notice = null;
        launcher.library.pin(shown.id, version) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.keep();
    }

    /// Chooses the version of the next install, one of `keptVersions`. Null leaves it to follow updates.
    pub fn installWith(launcher: *Launcher, version: ?engines.Version) Allocator.Error!void {
        const chosen = if (version) |given| launcher.engines.at(launcher.game.engine, given) orelse return else null;
        // The list's memory keeps what the version points at.
        launcher.resuming = null;
        launcher.install_version = if (chosen) |installed| installed.version else null;
        launcher.install_follows = chosen == null;
    }

    /// The engine that reads the discs and installs the game: the version chosen for the install, or else
    /// the one that will play it.
    pub fn installer(launcher: *const Launcher) ?engines.Installed {
        if (launcher.install_version) |version| return launcher.engines.at(launcher.game.engine, version);
        // That the installation shown stays on a version says nothing of the next one.
        return if (launcher.pinnedVersion() != null) launcher.engineOf(null) else launcher.engine();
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

    /// Whether an install that an earlier run of the launcher started still runs. The launcher waits
    /// for its end before it offers to resume it, or does anything else with the installations.
    pub fn installLeftRuns(launcher: *const Launcher) bool {
        return launcher.left_installing != null;
    }

    /// Whether a program holds the file `entry` in the data folder `path`.
    fn isHeldIn(io: Io, path: []const u8, entry: Entry) bool {
        const folder = Io.Dir.cwd().openDir(io, path, .{}) catch return false;
        defer folder.close(io);
        return held.isHeld(io, folder, entry.name());
    }

    /// Whether the player can pick a folder or an engine, or change the list.
    pub fn canPick(launcher: *const Launcher) bool {
        // While the engine lists something, its program can't be replaced, nor the folder.
        const lists = if (launcher.listing) |listing| listing.runs() else false;
        return launcher.checking == null and launcher.copying == null and launcher.removing == null and launcher.deleting == null and launcher.changing_mods == null and !lists and !launcher.installRuns() and !launcher.gameRuns() and !launcher.installLeftRuns();
    }

    /// Whether an install runs, or is being stopped. It uses the engine, and writes in the folder of the
    /// installation shown.
    pub fn installRuns(launcher: *const Launcher) bool {
        return if (launcher.installing) |installing| !installing.over else false;
    }

    /// What closing the launcher now would stop halfway. The game goes on without it.
    pub fn unfinished(launcher: *const Launcher) ?Unfinished {
        if (launcher.installRuns() and !launcher.installing.?.job.isCanceled()) return if (launcher.installing.?.completes) .complete else .install;
        if (launcher.copying) |copying| if (!copying.job.isCanceled()) return .copy;
        if (launcher.deleting) |deleting| if (!deleting.job.isCanceled()) return .delete;
        // One that is removed is gone in a moment.
        if (launcher.changing_mods) |changing| if (changing.what.canStop() and !changing.job.isCanceled()) return .mod;
        if (launcher.checking) |checking| if (checking.unpacking and !checking.job.isCanceled()) return .archive;
        if (launcher.getting) |getting| if (!getting.job.isCanceled()) return .download;
        return null;
    }

    /// Whether a download may still change the engines. One that was cancelled before it had the
    /// archive won't, however long it takes to end.
    fn mayGet(launcher: *const Launcher) bool {
        const getting = launcher.getting orelse return false;
        const reached = if (getting.step) |step| step == .unpacking else false;
        return reached or !getting.job.isCanceled();
    }

    /// Not during a download, which would change the engine under the game.
    pub fn canPlay(launcher: *const Launcher) bool {
        const known = launcher.state() orelse return false;
        const installed = launcher.engine() orelse return false;
        return launcher.canPick() and !launcher.mayGet() and known.allows(.play) and installed.isUsable();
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
        try launcher.followRepositories();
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
        // They are read once the change is over.
        if (launcher.deleting != null or launcher.changing_mods != null) return;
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

    /// Has the catalogue follow the repositories that the game's settings name now.
    fn followRepositories(launcher: *Launcher) Allocator.Error!void {
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        const file = if (launcher.game_settings) |*file| file else return launcher.catalogue.follow(&.{});
        const description = launcher.repositoriesDescription();
        // A file that can't be read may name others.
        const known = description != null and file.unread == null;
        try launcher.catalogue.follow(if (known) try catalogues.repositories(memory.allocator(), description.?, &file.document) else &.{});
    }

    /// Whether the player can change which repositories the game shown reads. A mod that is downloaded
    /// comes from the list as it is.
    pub fn canSetRepositories(launcher: *const Launcher) bool {
        if (!launcher.canSetGame() or launcher.changing_mods != null) return false;
        return launcher.repositoriesDescription() != null;
    }

    /// How the game shown keeps the list of its repositories. Null without a game, or for one without any.
    pub fn repositoriesDescription(launcher: *const Launcher) ?catalogues.Description {
        const description = (launcher.installation() orelse return null).game.mods orelse return null;
        return description.repositories;
    }

    /// Changes which repositories the game shown reads, in its settings. That asks nothing of the network.
    pub fn setRepositories(launcher: *Launcher, edit: repository_list.Edit) Allocator.Error!void {
        if (!launcher.canSetRepositories()) return;
        const file = &launcher.game_settings.?;
        // The change is to the list as the file has it now.
        try file.refresh(launcher.io);
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        const changes = try repository_list.plan(memory.allocator(), launcher.repositoriesDescription().?, &file.document, edit);
        if (file.change(launcher.io, changes)) {
            if (launcher.notice) |notice| if (notice.kind == .game_settings_not_kept) {
                launcher.notice = null;
            };
        } else |err| try launcher.report(.{ .game_settings_not_kept = .{ .file = file.name, .err = err } });
        try launcher.followRepositories();
        try launcher.followMods();
    }

    /// Reads the repositories of the game shown because the player asks for it.
    pub fn readCatalogue(launcher: *Launcher) Allocator.Error!void {
        try launcher.lookInCatalogue(true);
    }

    /// Has the catalogue there for the player, who opened it: it is read when it wasn't, or not whole.
    pub fn openCatalogue(launcher: *Launcher) Allocator.Error!void {
        const found = launcher.catalogue.found();
        if (found == null or found.?.failed.len > 0 or found.?.pending.len > 0) try launcher.readCatalogue();
    }

    /// Stops reading the repositories. What came of them stays.
    pub fn cancelCatalogue(launcher: *Launcher) Allocator.Error!void {
        try launcher.catalogue.cancel();
    }

    fn lookInCatalogue(launcher: *Launcher, asked: bool) Allocator.Error!void {
        const network = launcher.network orelse return;
        const description = (launcher.installation() orelse return).game.mods orelse return;
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        launcher.catalogue.read(network, description, try launcher.keptPictures(memory.allocator()), asked) catch |err| switch (err) {
            error.OutOfMemory => |other| return other,
            else => try launcher.report(.{ .no_thread = err }),
        };
    }

    /// The folder that keeps the pictures of the catalogue. Null when the launcher keeps nothing.
    fn keptPictures(launcher: *const Launcher, arena: Allocator) Allocator.Error!?[]const u8 {
        const folder = launcher.settings.folder orelse return null;
        return try std.fs.path.join(arena, &.{ try folder.join(arena, .cache), "thumbnails" });
    }

    /// Fetches the pictures of the mods at `places` in the catalogue, which the player sees.
    pub fn showPictures(launcher: *Launcher, places: []const usize) Allocator.Error!void {
        const network = launcher.network orelse return;
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        try launcher.catalogue.fetchPictures(network, try launcher.keptPictures(memory.allocator()), places);
    }

    /// What the player can do with a mod of the catalogue. Null while the launcher doesn't know which mods
    /// are there.
    pub fn actionOf(launcher: *const Launcher, entry: *const catalogues.Entry) ?catalogues.Action {
        const list = launcher.mods() orelse return null;
        if (!list.isRead() or list.unread != null or list.stale) return null;
        return catalogues.actionOf(list.description, entry, list.listing.mods, launcher.engineVersion(launcher.installation()), launcher.unreadOrigin(entry));
    }

    /// The repository that the game's settings say the archive of the mod `id` was downloaded from. Null
    /// for one that the player put there.
    fn originOf(launcher: *const Launcher, id: []const u8) ?[]const u8 {
        const file = if (launcher.game_settings) |*file| file else return null;
        const description = (launcher.installation() orelse return null).game.mods orelse return null;
        var lines = file.document.entries(description.downloaded_section);
        while (lines.next()) |line| {
            if (line.value.len == 0 or !description.isArchive(line.key)) continue;
            if (std.ascii.eqlIgnoreCase(description.plainName(line.key), id)) return line.value;
        }
        return null;
    }

    /// The repository that the mod of `entry` was downloaded from, when it is another one, which is in the
    /// list and isn't read. It may have that mod still, and it is the one that counts for it.
    fn unreadOrigin(launcher: *const Launcher, entry: *const catalogues.Entry) ?[]const u8 {
        const origin = launcher.originOf(entry.id) orelse return null;
        if (std.ascii.eqlIgnoreCase(origin, entry.repository) or !launcher.catalogue.isUnread(origin)) return null;
        return origin;
    }

    /// The newer version of `mod`, one of the mods shown, that the catalogue has and that can be installed.
    pub fn updateOf(launcher: *const Launcher, mod: *const Mod) ?*const catalogues.Entry {
        const found = launcher.catalogue.found() orelse return null;
        const list = launcher.mods() orelse return null;
        if (mod.kind == .folder) return null;
        const entry = &found.entries[found.find(list.description.plainName(mod.name)) orelse return null];
        return if ((launcher.actionOf(entry) orelse return null) == .update) entry else null;
    }

    /// How many of the mods shown have a newer version that `updateMods` installs.
    pub fn countUpdates(launcher: *const Launcher) usize {
        const list = launcher.mods() orelse return 0;
        var count: usize = 0;
        for (list.listing.mods) |*mod| if (launcher.updateOf(mod)) |entry| {
            count += @intFromBool(launcher.originOf(entry.id) != null);
        };
        return count;
    }

    /// Whether a mod of the catalogue can be installed now.
    pub fn canGetMod(launcher: *const Launcher) bool {
        return launcher.network != null and launcher.canChangeMods();
    }

    /// Installs the mod `id` of the catalogue, or its newer version.
    pub fn getMod(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        if (!launcher.canGetMod()) return;
        launcher.notice = null;
        try launcher.addDue(id);
        try launcher.getNext();
    }

    /// Installs the newer version of each mod that has one, one after the other. An archive that the player
    /// put there is left out, and they are told: `getMod` asks them about one.
    pub fn updateMods(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canGetMod()) return;
        const list = launcher.mods() orelse return;
        launcher.notice = null;
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        var own: std.ArrayList([]const u8) = .empty;
        for (list.listing.mods) |*mod| if (launcher.updateOf(mod)) |entry| {
            if (launcher.originOf(entry.id) != null) try launcher.addDue(entry.id) else try own.append(memory.allocator(), mod.name);
        };
        if (own.items.len > 0) try launcher.report(.{ .mods_left_out = try std.mem.join(memory.allocator(), ", ", own.items) });
        try launcher.getNext();
    }

    fn addDue(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        try launcher.mods_due.ensureUnusedCapacity(launcher.gpa, 1);
        launcher.mods_due.appendAssumeCapacity(try launcher.gpa.dupe(u8, id));
    }

    fn forgetDue(launcher: *Launcher) void {
        for (launcher.mods_due.items) |id| launcher.gpa.free(id);
        launcher.mods_due.clearRetainingCapacity();
    }

    /// Starts installing the next of the mods that are due.
    fn getNext(launcher: *Launcher) Allocator.Error!void {
        while (launcher.mods_due.items.len > 0 and launcher.changing_mods == null) {
            const id = launcher.mods_due.orderedRemove(0);
            defer launcher.gpa.free(id);
            const found = launcher.catalogue.found() orelse continue;
            const entry = &found.entries[found.find(id) orelse continue];
            if (entry.needs(launcher.engineVersion(launcher.installation())) != null or launcher.unreadOrigin(entry) != null) continue;
            const job: *mod_change.Change = try .create(launcher.gpa, launcher.io, launcher.wake);
            errdefer job.destroy();
            // The catalogue may be read again meanwhile.
            const arena = job.arena();
            const wanted: mod_change.Wanted = .{
                .id = try arena.dupe(u8, entry.id),
                .url = try arena.dupe(u8, entry.archive),
                .reach = entry.reach,
                .size = entry.size,
                .digest = entry.digest,
                .repository = try arena.dupe(u8, entry.repository),
                .asks = launcher.originOf(entry.id) == null,
            };
            try launcher.startModChange(job, .{ .getting = try arena.dupe(u8, entry.title()) }, mod_change.get, .{ launcher.network.?, wanted });
        }
    }

    /// What can be done about a mod that needs the version `needed` of the engine.
    pub const Remedy = enum {
        /// `updateEngine`.
        update,
        /// The engine is the player's own copy, which the launcher doesn't update: `manageEngine`.
        manage,
        /// The installation stays on its version, and a recent enough one is there or is out: `manageEngine`
        /// has it follow updates again.
        follow,
        /// The launcher hasn't found such a version yet, and can look: `lookForUpdates`.
        look,
        /// The launcher found none.
        wait,
    };

    pub fn remedyFor(launcher: *const Launcher, needed: engines.Version) Remedy {
        const pinned = launcher.pinnedVersion() != null;
        if (!pinned) if (launcher.engine()) |installed| if (installed.kind == .external) return .manage;
        if (pinned) if (launcher.engines.inUse(launcher.game.engine)) |installed| if (installed.version.order(needed) != .lt) return .follow;
        if (launcher.offer()) |found| if (found.kind != .external and found.release.version.order(needed) != .lt) return if (pinned) .follow else .update;
        return if (launcher.canLook() or launcher.looking != null) .look else .wait;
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
    pub fn canApply(launcher: *const Launcher, list: *const ModList) bool {
        return !list.stale and launcher.canWriteIn(launcher.library.find(list.id) orelse return false);
    }

    /// Returns whether they were written. If not, the player is told why.
    fn applyList(launcher: *Launcher, list: *ModList) Allocator.Error!bool {
        if (!launcher.canApply(list)) return false;
        const installed = launcher.library.find(list.id).?;
        const name = installed.game.settings.?.file;
        var other: ?game_settings.File = null;
        defer if (other) |*file| file.deinit();
        const file = try launcher.settingsOf(installed, &other);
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

    /// The settings file of the game that `installed` is. That of one that isn't shown is opened in
    /// `other`, for the caller to close.
    fn settingsOf(launcher: *Launcher, installed: library.Installation, other: *?game_settings.File) Allocator.Error!*game_settings.File {
        if (std.mem.eql(u8, installed.id, launcher.installation().?.id)) return &launcher.game_settings.?;
        other.* = try .open(launcher.gpa, launcher.io, installed.folder, installed.game.settings.?.file);
        return &other.*.?;
    }

    /// Whether the player can add a mod to the installation shown, or remove one.
    pub fn canChangeMods(launcher: *const Launcher) bool {
        const installed = launcher.installation() orelse return false;
        // Until the launcher has looked at the installation, it may put its mods right.
        return installed.game.mods != null and installed.condition != null and launcher.canPick() and launcher.canSetGame();
    }

    /// Adds the mod that the player gave as `given`: full paths, of one mod alone, with its checksum file
    /// or not. A mod of its name that is there is replaced only once `answerMod` says so.
    pub fn addMod(launcher: *Launcher, given: []const []const u8) Allocator.Error!void {
        if (!launcher.canChangeMods()) return;
        const description = launcher.installation().?.game.mods.?;
        var path: ?[]const u8 = null;
        for (given) |one| {
            // It is looked for beside the archive.
            if (given.len > 1 and description.isChecksumFile(one)) continue;
            if (path != null) return launcher.report(.one_mod_at_a_time);
            path = one;
        }
        const job: *mod_change.Change = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const own = try job.arena().dupe(u8, path orelse given[0]);
        try launcher.startModChange(job, .{ .adding = own }, mod_change.add, .{own});
    }

    /// Removes the mod called `name`, exactly as the folder has it, with its checksum file and its lines in
    /// the game's settings, and with `saved` what it saved. The screens ask the player first.
    pub fn removeMod(launcher: *Launcher, name: []const u8, saved: bool) Allocator.Error!void {
        if (!launcher.canChangeMods()) return;
        const job: *mod_change.Change = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const own = try job.arena().dupe(u8, name);
        try launcher.startModChange(job, .{ .removing = own }, mod_change.remove, .{ own, saved });
    }

    fn startModChange(launcher: *Launcher, job: *mod_change.Change, what: @FieldType(ChangingMods, "what"), comptime work: anytype, args: anytype) Allocator.Error!void {
        const installed = launcher.installation().?;
        // What went wrong with one of several stays.
        if (what != .getting) launcher.notice = null;
        // Nothing of the folder may be open.
        if (launcher.mods()) |list| list.rest();
        const order: mod_change.Order = .{ .description = installed.game.mods.?, .game = try job.arena().dupe(u8, installed.folder) };
        if (!try launcher.started(job, work, .{order} ++ args)) return;
        launcher.changing_mods = .{ .job = job, .id = try job.arena().dupe(u8, installed.id), .what = what };
    }

    /// Says whether the mod that is there already is replaced. If not, nothing is added.
    pub fn answerMod(launcher: *Launcher, replace: bool) void {
        const changing = if (launcher.changing_mods) |*changing| changing else return;
        if (changing.asking == null) return;
        changing.asking = null;
        changing.job.answer(replace);
    }

    /// Asks the mod being added to stop, which leaves nothing of it. Those that are due aren't installed.
    pub fn cancelMod(launcher: *Launcher) void {
        launcher.forgetDue();
        if (launcher.changing_mods) |changing| changing.job.cancel();
    }

    /// Takes in what came of adding or removing a mod. Returns the name of the one that was added.
    fn tookMod(launcher: *Launcher, changing: *ChangingMods, event: mod_change.Event) Allocator.Error!?[]const u8 {
        const installed = launcher.library.find(changing.id).?;
        const description = installed.game.mods.?;
        const list = launcher.mods();
        switch (event) {
            .progress => |progress| changing.progress = progress,
            .taken => |name| changing.asking = name,
            .ready => |name| changing.job.answer(try launcher.dropLines(installed, name, &.{description.downloaded_section})),
            .added => |mod| {
                if (list) |known| known.stale = true;
                if (mod.has_folders) try launcher.report(.{ .mod_has_folders = mod.name });
                return mod.name;
            },
            .origin => |origin| {
                if (list) |known| known.stale = true;
                try launcher.noteDownload(installed, origin.name, origin.repository);
                changing.job.answer(true);
            },
            .not_fetched => |err| try launcher.reportAlso(.{ .mod_not_fetched = .{ .name = changing.what.getting, .err = err } }),
            .removed => |name| {
                if (list) |known| known.stale = true;
                // Another mod can share its lines, on a disk that tells the cases apart.
                const shared = if (list) |known| for (known.listing.mods) |mod| {
                    if (!std.mem.eql(u8, mod.name, name) and std.ascii.eqlIgnoreCase(mod.name, name)) break true;
                } else false else false;
                if (!shared) _ = try launcher.dropLines(installed, name, &.{ description.order_section, description.downloaded_section });
            },
            .refused => |why| try launcher.reportAlso(.{ .mod_refused = .{
                .file = switch (changing.what) {
                    .adding => |path| std.fs.path.basename(path),
                    .getting, .removing => |name| name,
                },
                .why = why,
            } }),
            .failed => |failed| {
                if (list) |known| known.stale = true;
                try launcher.reportAlso(switch (changing.what) {
                    .getting => |name| .{ .mod_not_added = .{ .file = name, .path = failed.path, .err = failed.err } },
                    .adding => |path| .{ .mod_not_added = .{ .file = std.fs.path.basename(path), .path = failed.path, .err = failed.err } },
                    .removing => |name| .{ .mod_not_removed = .{ .name = name, .err = failed.err } },
                });
            },
            .left => |path| try launcher.report(.{ .mod_left = path }),
        }
        return null;
    }

    /// Has the game's settings say that the mod `name` was downloaded from `repository`.
    fn noteDownload(launcher: *Launcher, installed: library.Installation, name: []const u8, repository: []const u8) Allocator.Error!void {
        var other: ?game_settings.File = null;
        defer if (other) |*file| file.deinit();
        const file = try launcher.settingsOf(installed, &other);
        const line: game_settings.Change = .{ .section = installed.game.mods.?.downloaded_section, .key = name, .value = repository };
        // The mod loads without it.
        file.change(launcher.io, &.{line}) catch |err| try launcher.reportAlso(.{ .game_settings_not_kept = .{ .file = file.name, .err = err } });
    }

    /// Takes the lines of the mod `name` out of `sections` of the game's settings. Returns whether they
    /// are gone. If not, the player is told why.
    fn dropLines(launcher: *Launcher, installed: library.Installation, name: []const u8, sections: []const []const u8) Allocator.Error!bool {
        var other: ?game_settings.File = null;
        defer if (other) |*file| file.deinit();
        const file = try launcher.settingsOf(installed, &other);
        try file.refresh(launcher.io);
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        const arena = memory.allocator();
        var changes: std.ArrayList(game_settings.Change) = .empty;
        for (sections) |section| {
            var lines = file.document.entries(section);
            // A name can have several lines.
            while (lines.next()) |line| if (std.ascii.eqlIgnoreCase(line.key, name)) {
                try changes.append(arena, .{ .section = section, .key = try arena.dupe(u8, line.key), .value = null });
            };
        }
        if (changes.items.len == 0 and file.unread == null) return true;
        file.change(launcher.io, changes.items) catch |err| {
            try launcher.report(.{ .game_settings_not_kept = .{ .file = file.name, .err = err } });
            return false;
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
            .remove => if (launcher.canPick()) try launcher.takeOff(launcher.installation().?.id),
        }
    }

    /// Whether the player can change the game's settings: the installation's state offers it, their
    /// file could be read, nothing works on its folder, and the game, which writes the whole file as
    /// it ends, doesn't run.
    pub fn canSetGame(launcher: *const Launcher) bool {
        const file = launcher.game_settings orelse return false;
        return file.unread == null and launcher.canWriteIn(launcher.installation().?);
    }

    /// Whether the launcher may write in the settings file of the game that `installed` is.
    fn canWriteIn(launcher: *const Launcher, installed: library.Installation) bool {
        const known = launcher.stateOf(installed) orelse return false;
        return known.allows(.change_settings) and launcher.copying == null and launcher.deleting == null and !launcher.installRuns() and !launcher.gameRuns() and !launcher.installLeftRuns();
    }

    /// The settings of the installation shown, for the engine that plays it.
    pub fn sheet(launcher: *const Launcher) ?Sheet {
        const file = if (launcher.game_settings) |*file| file else return null;
        const shown = launcher.installation() orelse return null;
        return .{
            .description = if (shown.game.settings) |*described| described else return null,
            .document = &file.document,
            .version = if (launcher.engine()) |installed| installed.version else null,
        };
    }

    /// Does what the player asked of the game's settings, in their file. Does nothing while they
    /// can't be changed.
    pub fn setGame(launcher: *Launcher, wish: Sheet.Wish) Allocator.Error!void {
        if (!launcher.canSetGame()) return;
        const shown = launcher.sheet().?;
        const file = &launcher.game_settings.?;
        file.apply(launcher.io, shown.description, shown.version, wish) catch |err| return launcher.report(.{ .game_settings_not_kept = .{ .file = file.name, .err = err } });
        if (launcher.notice) |notice| if (notice.kind == .game_settings_not_kept) {
            launcher.notice = null;
        };
    }

    /// Whether the player needs the engine to be downloaded: there is none, or it can't be used.
    pub fn canDownload(launcher: *const Launcher) bool {
        if (!launcher.canGet()) return false;
        if (launcher.pinnedVersion()) |version| if (!launcher.game.engine.supports(version)) return false;
        const installed = launcher.engine() orelse return true;
        if (launcher.notice) |notice| if (notice.kind == .game_unstartable) return true;
        // While the launcher hasn't asked the engine yet, it may be fine.
        return installed.answer != null and !installed.isUsable();
    }

    /// Whether a release can be downloaded now. The launcher waits for GitHub's answer first, so as
    /// not to ask it twice.
    fn canGet(launcher: *const Launcher) bool {
        return launcher.network != null and launcher.getting == null and launcher.looking == null and launcher.removing == null and !launcher.installRuns() and !launcher.gameRuns() and !launcher.installLeftRuns();
    }

    /// Downloads the latest release of the engine, and makes it the engine. For an installation that
    /// stays on a version, it downloads that one.
    pub fn download(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canDownload()) return;
        if (launcher.pinnedVersion()) |version| try launcher.get(.{ .version = version }) else try launcher.getLatest();
    }

    fn getLatest(launcher: *Launcher) Allocator.Error!void {
        try launcher.get(if (launcher.news.ready and launcher.isWanted(launcher.news.release.?)) .{ .release = launcher.news.release.? } else .latest);
    }

    /// Whether the player takes releases of this kind.
    fn isWanted(launcher: *const Launcher, release: Release) bool {
        return launcher.preferences().prereleases or (!release.prerelease and release.version.pre == null);
    }

    /// Whether the player can have GitHub asked for the latest release. It is asked again only when
    /// it didn't answer.
    pub fn canLook(launcher: *const Launcher) bool {
        if (launcher.network == null or launcher.looking != null or launcher.getting != null) return false;
        const answered = launcher.news.answered orelse return true;
        return answered != launcher.preferences().prereleases;
    }

    /// Looks for a newer engine, apart from all the rest. `offer` tells what was found.
    pub fn lookForUpdates(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canLook()) return;
        const prereleases = launcher.preferences().prereleases;
        const job: *updates.Look = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const wanted = launcher.game.engine;
        job.start(updates.look, .{updates.Question{
            .network = launcher.network.?,
            .repository = wanted.repository,
            .prereleases = prereleases,
            .kept = if (launcher.settings.folder) |folder| try updates.Question.keptIn(job.arena(), folder, wanted.id, prereleases) else null,
        }}) catch |err| {
            launcher.news.failed = err;
            return job.destroy();
        };
        launcher.looking = .{ .job = job, .prereleases = prereleases };
    }

    /// The newer release there is for the engine that Play starts, to show. One the player went back
    /// from says so. When the installation shown stays on its version, it is for the version in use,
    /// which the others follow.
    pub fn offer(launcher: *const Launcher) ?updates.Offer {
        const installed = (if (launcher.pinnedVersion() != null) launcher.engines.inUse(launcher.game.engine) else launcher.engine()) orelse return null;
        const release = launcher.news.release orelse return null;
        if (!installed.isUsable() or !launcher.isWanted(release)) return null;
        return .of(&launcher.news, installed, launcher.engines.left(installed.engine));
    }

    /// Whether `updateEngine` can do something now: from any screen, so that one that needs a newer
    /// engine can ask for it.
    pub fn canUpdate(launcher: *const Launcher) bool {
        const found = launcher.offer() orelse return false;
        return found.kind != .external and launcher.canGet() and launcher.canChangeEngines();
    }

    /// Installs the release that `offer` gives, and makes it the version in use. `getting` tells how
    /// far it is.
    pub fn updateEngine(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canUpdate()) return;
        launcher.automatic_due = false;
        const release = launcher.offer().?.release;
        // The player who went back has it already.
        for (launcher.engines.items.items) |installed| {
            if (installed.engine != launcher.game.engine or installed.kind != .managed or !installed.isUsable()) continue;
            if (installed.version.order(release.version) == .eq) return launcher.useVersion(installed.id);
        }
        try launcher.get(.{ .release = release });
    }

    /// Whether the engines on this machine can be changed. Not while one reads a disc or installs the
    /// game: Windows holds the files of a program that runs.
    pub fn canChangeEngines(launcher: *const Launcher) bool {
        return launcher.canPick() and !launcher.mayGet() and !launcher.discs.isLooking() and !launcher.completion.discs.isLooking();
    }

    /// Whether `useVersion` would change something with `installed`.
    pub fn canUse(launcher: *const Launcher, installed: engines.Installed) bool {
        if (!installed.isUsable() or !launcher.canChangeEngines()) return false;
        const now = if (launcher.pinnedVersion() != null and installed.kind == .managed) launcher.engines.inUse(installed.engine) else launcher.engine();
        return now == null or !std.mem.eql(u8, now.?.id, installed.id);
    }

    /// Plays with the engine `id` of the list from now on. A managed one is for every installation
    /// that follows the version in use, and for the one shown, unless that one stays on its version.
    pub fn useVersion(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        if (!launcher.canChangeEngines()) return;
        const installed = launcher.engines.find(id) orelse return;
        launcher.notice = null;
        switch (installed.answer orelse return) {
            .version => {},
            .too_old => |version| return launcher.report(.{ .engine_too_old = version }),
            .stranger => return launcher.report(.{ .not_engine = installed.program }),
            .unstartable => |err| return launcher.report(.{ .engine_unstartable = .{ .program = installed.program, .err = err } }),
        }
        const shown = if (launcher.installation()) |given| given.id else null;
        launcher.putInUse(installed, if (installed.kind == .managed) launcher.unlessPinned(shown) else shown) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.keep();
    }

    /// The engines that the installation shown can be switched to at once with `useVersion`, for a screen
    /// that shows its engine: the version the launcher keeps, and the player's own copies. The one that
    /// plays it isn't among them. From a version it stays on, `manageEngine` leads to the one the launcher
    /// keeps. In `arena`.
    pub fn otherEngines(launcher: *const Launcher, arena: Allocator) Allocator.Error![]const engines.Installed {
        const playing = launcher.engine();
        if (playing == null and launcher.pinnedVersion() == null) return &.{};
        const wanted = launcher.game.engine;
        var others: std.ArrayList(engines.Installed) = .empty;
        if (playing != null and playing.?.kind == .external) if (launcher.engines.inUse(wanted)) |kept| {
            if (kept.isUsable()) try others.append(arena, kept);
        };
        for (launcher.engines.items.items) |installed| {
            if (installed.kind != .external or installed.engine != wanted or !installed.isUsable()) continue;
            if (playing == null or !std.mem.eql(u8, installed.id, playing.?.id)) try others.append(arena, installed);
        }
        return others.items;
    }

    /// Has the launcher look after the engine of the installation shown, which follows the version in
    /// use from then on, also when it stayed on a version. Without one the launcher downloads the latest. The player's own copy stays as
    /// it is.
    pub fn manageEngine(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.canPick()) return;
        launcher.beside = null;
        launcher.notice = null;
        const shown = launcher.installation();
        const id = if (shown) |installed| installed.id else null;
        const kept = launcher.engines.inUse(launcher.game.engine);
        // One that wasn't asked yet may be fine.
        if (kept) |installed| if (installed.answer == null or installed.isUsable()) {
            launcher.putInUse(installed, id) catch |err| return launcher.report(.{ .not_kept = err });
            return launcher.keep();
        };
        if (id) |given| launcher.library.setEngine(given, null) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.keep();
        launcher.managed_due = !launcher.mayGet();
    }

    /// Plays the installation shown with the engine that came with it, where it is.
    pub fn useBeside(launcher: *Launcher) Allocator.Error!void {
        const found = launcher.beside orelse return;
        if (launcher.canPick() and found.answer == .version) try launcher.chose(.external, found.program, found.answer.version);
    }

    /// The version that `goBack` puts in use. Null when there is none, or when an external engine
    /// plays the game.
    pub fn versionBefore(launcher: *const Launcher) ?engines.Installed {
        if (launcher.pinnedVersion() != null) return launcher.engines.before(launcher.game.engine);
        const installed = launcher.engine() orelse return null;
        return if (installed.kind == .managed) launcher.engines.before(installed.engine) else null;
    }

    /// Plays with the version before the one in use. The player stays there until they ask for
    /// another. It is for every installation that follows the version in use, unlike `stayOn`.
    pub fn goBack(launcher: *Launcher) Allocator.Error!void {
        const before = launcher.versionBefore() orelse return;
        try launcher.useVersion(before.id);
    }

    /// Whether the engine `id` plays an installation, or would play the first one.
    pub fn isInUse(launcher: *const Launcher, id: []const u8) bool {
        return launcher.isFollowed(id) or launcher.hasStaying(id);
    }

    /// The same, without the installations that stay on a version.
    pub fn isFollowed(launcher: *const Launcher, id: []const u8) bool {
        if (launcher.installation() == null) if (launcher.engine()) |installed| if (std.mem.eql(u8, installed.id, id)) return true;
        for (launcher.library.items.items) |installed| {
            if (installed.pinned == null and launcher.isPlayedBy(installed, id)) return true;
        }
        return false;
    }

    fn hasStaying(launcher: *const Launcher, id: []const u8) bool {
        for (launcher.library.items.items) |installed| {
            if (installed.pinned != null and launcher.isPlayedBy(installed, id)) return true;
        }
        return false;
    }

    fn isPlayedBy(launcher: *const Launcher, installed: library.Installation, id: []const u8) bool {
        const own = launcher.engineOf(installed) orelse return false;
        return std.mem.eql(u8, own.id, id);
    }

    /// The installations that stay on the version whose engine is `id`, in `arena`.
    pub fn stayingOn(launcher: *const Launcher, arena: Allocator, id: []const u8) Allocator.Error![]const library.Installation {
        var found: std.ArrayList(library.Installation) = .empty;
        for (launcher.library.items.items) |installed| {
            if (installed.pinned != null and launcher.isPlayedBy(installed, id)) try found.append(arena, installed);
        }
        return found.items;
    }

    /// The version that plays in place of the engine `id` once it is removed. Null when there is none.
    /// No other takes its place for the installations that stay on it.
    pub fn heirOf(launcher: *const Launcher, id: []const u8) ?engines.Installed {
        const installed = launcher.engines.find(id) orelse return null;
        return switch (installed.kind) {
            .managed => launcher.engines.heir(installed),
            .external => launcher.engines.inUse(installed.engine),
        };
    }

    /// Removes the engine `id`: a managed one with its files, an external one from the list alone.
    /// Does nothing to one that is in use unless the player confirmed it.
    pub fn removeEngine(launcher: *Launcher, id: []const u8, confirmed: bool) Allocator.Error!void {
        if (!launcher.canChangeEngines()) return;
        const installed = launcher.engines.find(id) orelse return;
        if (launcher.isInUse(installed.id) and !confirmed) return;
        launcher.notice = null;
        switch (installed.kind) {
            .external => try launcher.dropEngine(installed.id),
            .managed => {
                const job: *stores.Removal = try .create(launcher.gpa, launcher.io, launcher.wake);
                errdefer job.destroy();
                try launcher.startRemoval(job, try job.arena().dupe(engines.Installed, &.{installed}), true);
            },
        }
    }

    /// Removes the versions that are older than the ones the player keeps, except those in use and the one
    /// chosen for the next install.
    fn tidy(launcher: *Launcher) Allocator.Error!void {
        const job: *stores.Removal = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const arena = job.arena();
        var old: std.ArrayList(engines.Installed) = .empty;
        for (try launcher.engines.outdated(arena, launcher.game.engine, launcher.preferences().older_versions)) |installed| {
            const chosen = if (launcher.install_version) |version| installed.version.order(version) == .eq else false;
            if (!chosen and !launcher.isInUse(installed.id)) try old.append(arena, installed);
        }
        if (old.items.len == 0) return job.destroy();
        try launcher.startRemoval(job, old.items, false);
    }

    /// Takes over `job`, whose memory holds `versions`.
    fn startRemoval(launcher: *Launcher, job: *stores.Removal, versions: []const engines.Installed, asked: bool) Allocator.Error!void {
        const folder = launcher.settings.folder orelse return job.destroy();
        const installations = try launcher.library.foldersBut(job.arena(), null);
        job.start(stores.removeAll, .{ try Store.in(folder, job.arena()), versions, installations }) catch |err| {
            if (asked) try launcher.report(.{ .no_thread = err });
            return job.destroy();
        };
        launcher.removing = .{ .job = job, .asked = asked };
    }

    /// Asks the removal of a version to stop. One that has left the store by then is gone all the same.
    pub fn cancelRemoval(launcher: *Launcher) void {
        if (launcher.removing) |removing| removing.job.cancel();
    }

    /// Takes in what came of removing a version. One that stays though the launcher doesn't keep it is
    /// tried again after the next update, so the player isn't told unless they asked.
    fn tookRemoval(launcher: *Launcher, asked: bool, event: stores.RemovalEvent) Allocator.Error!void {
        switch (event) {
            .removed => |removed| {
                const installed = launcher.engines.find(removed.id) orelse return;
                switch (removed.how) {
                    .deleted, .gone => try launcher.dropEngine(removed.id),
                    .elsewhere => {
                        try launcher.dropEngine(removed.id);
                        try launcher.report(.{ .version_elsewhere = installed.program });
                    },
                    .holds => |path| if (asked) try launcher.report(.{ .version_holds = .{ .version = installed.version, .path = path } }),
                }
            },
            .failed => |failed| if (asked) if (launcher.engines.find(failed.id)) |installed| {
                try launcher.report(.{ .version_not_removed = .{ .version = installed.version, .err = failed.err } });
            },
        }
    }

    /// Takes the engine `id` off the list, and from the installations that have it.
    fn dropEngine(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        if (launcher.install_version != null) if (launcher.installer()) |chosen| if (std.mem.eql(u8, chosen.id, id)) {
            launcher.install_version = null;
        };
        launcher.engines.remove(id) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.library.forgetEngine(id);
        try launcher.keep();
    }

    const Wanted = union(enum) {
        latest,
        /// The latest one, which is known.
        release: Release,
        /// This one, for an installation that stays on it.
        version: engines.Version,
    };

    /// Downloads what is `wanted`. A release becomes the engine.
    fn get(launcher: *Launcher, wanted: Wanted) Allocator.Error!void {
        launcher.notice = null;
        const folder = launcher.settings.folder orelse return launcher.report(.{ .download_failed = error.NoFolder });
        try launcher.noteEngine(strings.launcher_log.downloading, switch (wanted) {
            .latest => null,
            .version => |version| version,
            .release => |release| release.version,
        });
        const prereleases = launcher.preferences().prereleases;
        const job: *downloads.Download = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        if (!try launcher.started(job, downloads.run, .{downloads.Order{
            .network = launcher.network.?,
            .engine = launcher.game.engine,
            .store = try .in(folder, job.arena()),
            .prereleases = prereleases,
            .release = if (wanted == .release) try wanted.release.dupe(job.arena()) else null,
            // The library's memory holds it, which lives longer than the job.
            .version = if (wanted == .version) wanted.version else null,
            .kept = try updates.Question.keptIn(job.arena(), folder, launcher.game.engine.id, prereleases),
        }})) return;
        launcher.getting = .{ .job = job, .prereleases = prereleases, .version = if (wanted == .version) wanted.version else null, .id = if (launcher.installation()) |shown| shown.id else null };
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
        // The game may use its mods.
        const mends = !launcher.gameRuns();
        const programs = try arena.dupe(engines.Installed, known);
        if (launcher.engine()) |shown| for (programs) |*program| {
            if (std.mem.eql(u8, program.id, shown.id)) std.mem.swap(engines.Installed, &programs[0], program);
        };
        if (!try launcher.started(job, survey, .{ launcher.game, folders, programs, mends })) return;
        launcher.surveying = job;
    }

    /// What `folders` and `programs` point at is in the lists' memory, which lives longer than the job.
    /// `mends` says whether the mods may be put right.
    fn survey(job: *Survey, game: *const Game, folders: []const library.Installation, programs: []const engines.Installed, mends: bool) Io.Cancelable!void {
        surveyAll(job, game, folders, programs, mends) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
    }

    fn surveyAll(job: *Survey, game: *const Game, folders: []const library.Installation, programs: []const engines.Installed, mends: bool) !void {
        const first = @min(1, folders.len);
        for (folders[0..first]) |installed| try surveyFolder(job, installed, mends);
        for (programs) |program| try job.send(.{ .engine = .{ .id = program.id, .answer = try engines.askAgain(job.arena(), job.io, game, program) } });
        for (folders[first..]) |installed| try surveyFolder(job, installed, mends);
    }

    fn surveyFolder(job: *Survey, installed: library.Installation, mends: bool) !void {
        const found = try condition.look(job.arena(), job.io, installed.game, installed.folder);
        // Until the launcher knows the condition, the game isn't played or copied, nor its mods changed.
        if (mends and found == .writable) if (installed.game.mods) |description| try mendMods(job, installed, description);
        try job.send(.{ .folder = .{
            .id = installed.id,
            .path = installed.folder,
            .condition = found,
            .unfinished = try mark.isIn(job.io, installed.folder),
            .origin = try disk.originAt(job.io, installed.folder),
            .missing = try missingIn(job.io, installed.game, installed.folder),
        } });
    }

    fn mendMods(job: *Survey, installed: library.Installation, description: *const ModDescription) !void {
        const Recording = struct {
            job: *Survey,
            id: []const u8,

            fn record(context: *anyopaque, origin: mod_place.Origin) anyerror!void {
                const recording: *@This() = @ptrCast(@alignCast(context));
                try recording.job.ask(.{ .origin = .{ .id = recording.id, .origin = origin } });
            }
        };
        var recording: Recording = .{ .job = job, .id = installed.id };
        const mended = mod_place.mend(job.arena(), job.io, description, installed.folder, .{ .context = &recording, .record = Recording.record }) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.OutOfMemory => return error.OutOfMemory,
            // The next change of the mods tries again, and says what is wrong.
            else => return,
        };
        if (mended) try job.send(.{ .mended = installed.id });
    }

    /// Looks for the game in the folder `path`, and adds it to the installations. When it is in the
    /// list already, that installation is shown.
    pub fn pickFolder(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        try launcher.startCheck(checkFolder, path, .add, .{});
    }

    /// Looks for the game in the folder `path`, where the installation shown is now.
    pub fn locate(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        const installed = launcher.installation() orelse return;
        try launcher.startCheck(checkFolder, path, .{ .locate = installed.id }, .{});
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
        // The player has another game to play now.
        launcher.install_waits = false;
        // It was for the one shown before.
        try launcher.completion.reset();
        launcher.beside = null;
        launcher.forgetMods();
        // Those the launcher has are read again: the folder may be another one. So are those that the
        // launch options name.
        if (launcher.mods() != null or launcher.namesMods()) try launcher.readMods() else try launcher.readGameSettings();
    }

    /// Takes the installation `id` off the list, and leaves its files alone.
    pub fn remove(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        if (!launcher.canPick()) return;
        for (launcher.mod_lists.items) |list| if (list == launcher.mods() and std.mem.eql(u8, list.id, id) and list.hasChanges()) {
            launcher.question = .remove;
            return;
        };
        try launcher.takeOff(id);
    }

    fn takeOff(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        launcher.notice = null;
        launcher.library.remove(id) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.shownChanged();
        try launcher.keep();
    }

    /// Copies the game of the installation shown into a new folder in `parent`. The installation is
    /// in that folder from then on, and its old folder stays as it was.
    pub fn copyTo(launcher: *Launcher, parent: []const u8) Allocator.Error!void {
        try launcher.startCopy(parent, .move);
    }

    /// Copies the game of the installation shown into a new folder in `parent`, as an installation of
    /// its own, which is then shown.
    pub fn duplicate(launcher: *Launcher, parent: []const u8) Allocator.Error!void {
        try launcher.startCopy(parent, .duplicate);
    }

    fn startCopy(launcher: *Launcher, parent: []const u8, purpose: CopyPurpose) Allocator.Error!void {
        const installed = launcher.installation() orelse return;
        if (!launcher.canPick() or !installed.isWhole()) return;
        launcher.notice = null;
        const job: *copy.Copy = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const name = std.fs.path.basename(installed.folder);
        const command: copy.Command = .{
            .from = installed.folder,
            .parent = try job.arena().dupe(u8, parent),
            .data = launcher.settings.folder,
            .mods = installed.game.mods,
            // The game may be at the root of a disc, which has no name.
            .name = if (name.len > 0) name else installed.game.id,
        };
        if (!try launcher.started(job, copy.run, .{command})) return;
        launcher.copying = .{ .job = job, .id = installed.id, .purpose = purpose, .parent = command.parent };
    }

    /// Asks the copy to stop. It is over once what it had made is removed.
    pub fn cancelCopy(launcher: *Launcher) void {
        if (launcher.copying) |copying| copying.job.cancel();
    }

    /// Deletes the folder of the installation `id` with all it holds, and takes it off the list. Only a
    /// folder the launcher made, and never while the game runs. The screens ask the player first. An
    /// installation whose folder can't be deleted whole stays in the list, as incomplete.
    pub fn delete(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        const installed = launcher.library.find(id) orelse return;
        if (!launcher.canPick() or !installed.isDeletable()) return;
        launcher.notice = null;
        const job: *deletion.Delete = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        // Nothing of the folder may be open.
        for (launcher.mod_lists.items) |list| if (std.mem.eql(u8, list.id, installed.id)) list.rest();
        if (!try launcher.started(job, deletion.run, .{deletion.Order{
            .what = .{ .installation = installed },
            .kept = try launcher.keptPlaces(job.arena(), installed.id),
        }})) return;
        launcher.deleting = .{ .job = job, .id = installed.id, .folder = installed.folder, .incomplete = installed.incomplete };
    }

    /// Asks the deletion to stop. What was deleted by then is gone.
    pub fn cancelDelete(launcher: *Launcher) void {
        if (launcher.deleting) |deleting| deleting.job.cancel();
    }

    /// Every place that a folder to delete may not hold, but the folder of the installation `id`.
    fn keptPlaces(launcher: *const Launcher, arena: Allocator, id: ?[]const u8) Allocator.Error![]const []const u8 {
        var kept: std.ArrayList([]const u8) = .empty;
        try kept.appendSlice(arena, launcher.guarded);
        if (launcher.settings.folder) |data| try kept.append(arena, data.path);
        try kept.appendSlice(arena, try launcher.library.foldersBut(arena, id));
        if (launcher.installRuns()) try kept.append(arena, try arena.dupe(u8, launcher.installing.?.folder));
        // The player may keep an engine in the game's folder.
        for (launcher.engines.items.items) |known| try kept.append(arena, try arena.dupe(u8, known.program));
        return kept.items;
    }

    /// The last word before files are deleted: whether they may be. From then on the settings say that
    /// the installation is incomplete, so that a launcher that stops halfway leaves it so.
    fn allowDelete(launcher: *Launcher, deleting: Deleting) Allocator.Error!bool {
        const installed = launcher.library.find(deleting.id) orelse return false;
        if (launcher.gameRuns() or !installed.isDeletable() or !std.mem.eql(u8, installed.folder, deleting.folder)) return false;
        launcher.markForDelete(deleting.id) catch |err| {
            launcher.library.setIncomplete(deleting.id, deleting.incomplete) catch {};
            try launcher.report(.{ .delete_unkept = err });
            return false;
        };
        return true;
    }

    fn markForDelete(launcher: *Launcher, id: []const u8) !void {
        try launcher.library.setIncomplete(id, true);
        try launcher.settings.save(launcher.io);
    }

    fn cleanLeftovers(launcher: *Launcher) Allocator.Error!void {
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        for (try leftovers.all(launcher.settings, memory.allocator())) |found| {
            const job: *deletion.Delete = try .create(launcher.gpa, launcher.io, launcher.wake);
            errdefer job.destroy();
            const arena = job.arena();
            const left: leftovers.Leftover = .{ .id = try arena.dupe(u8, found.id), .folder = try arena.dupe(u8, found.folder) };
            const order: deletion.Order = .{ .what = .{ .copy = left.folder }, .kept = try launcher.keptPlaces(arena, null) };
            try launcher.cleaning.ensureUnusedCapacity(launcher.gpa, 1);
            // The next start tries again.
            job.start(deletion.run, .{order}) catch {
                job.destroy();
                continue;
            };
            launcher.cleaning.appendAssumeCapacity(.{ .job = job, .left = left });
        }
    }

    fn forgetLeftover(launcher: *Launcher, id: []const u8) Allocator.Error!void {
        try leftovers.forget(launcher.settings, id);
        try launcher.keep();
    }

    /// Takes in what came of deleting what a copy or an addition left.
    fn tookCleaning(launcher: *Launcher, cleaning: Cleaning, event: deletion.Event) Allocator.Error!void {
        switch (event) {
            .ready => cleaning.job.answer(true),
            .done => try launcher.forgetLeftover(cleaning.left.id),
            .refused => |why| switch (why) {
                .gone => try launcher.forgetLeftover(cleaning.left.id),
                // Its disk may be away: the next start tries again.
                .unreadable => {},
                .holds_game => try launcher.report(.{ .files_held = cleaning.left.folder }),
                // It isn't only what the copy left any more, so it is the player's.
                .not_made, .another, .root, .link, .keeps, .other => {
                    try launcher.forgetLeftover(cleaning.left.id);
                    try launcher.report(.{ .copy_left = cleaning.left.folder });
                },
            },
            .stopped => |stopped| if (stopped.err != error.Canceled) try launcher.report(.{ .copy_left = cleaning.left.folder }),
        }
    }

    /// Takes in what came of deleting the files of an installation.
    fn tookDelete(launcher: *Launcher, deleting: Deleting, event: deletion.Event) Allocator.Error!void {
        switch (event) {
            .ready => deleting.job.answer(try launcher.allowDelete(deleting)),
            .done => {
                launcher.library.remove(deleting.id) catch |err| return launcher.report(.{ .not_kept = err });
                try launcher.shownChanged();
                try launcher.keep();
            },
            .refused => |why| try launcher.report(.{ .delete_refused = .{ .folder = deleting.folder, .why = why } }),
            .stopped => |stopped| {
                if (!stopped.touched) {
                    launcher.library.setIncomplete(deleting.id, deleting.incomplete) catch |err| return launcher.report(.{ .not_kept = err });
                    try launcher.keep();
                }
                if (stopped.err != error.Canceled) try launcher.report(.{ .delete_failed = .{
                    .folder = deleting.folder,
                    .path = stopped.path,
                    .err = stopped.err,
                    .touched = stopped.touched,
                } });
            },
        }
    }

    /// The program of the engine for the next install, when it can be used. Not while an archive is
    /// added: its engine may take the place of this one, so a disc given meanwhile waits until that is
    /// over.
    fn usableProgram(launcher: *const Launcher) ?[]const u8 {
        return launcher.usableOf(launcher.installer());
    }

    /// The engine that adds to the installation shown: the one that plays it, whatever version a new
    /// install would use.
    fn completingEngine(launcher: *const Launcher) ?engines.Installed {
        return launcher.engineOf(launcher.installation() orelse return null);
    }

    /// The program of `chosen`, under the conditions of `usableProgram`.
    fn usableOf(launcher: *const Launcher, chosen: ?engines.Installed) ?[]const u8 {
        // A disc given while a version is removed waits: it may be that one.
        if (launcher.removing != null) return null;
        if (launcher.checking) |checking| if (checking.unpacking) return null;
        const installed = chosen orelse return null;
        return if (installed.isUsable()) installed.program else null;
    }

    /// Looks at the file or folder `path`, given for the medium `index` of the game.
    pub fn pickDisc(launcher: *Launcher, index: usize, path: []const u8) Allocator.Error!void {
        launcher.notice = null;
        launcher.resuming = null;
        // The folder of a drive is the disc in it, so that the install can ask for the one that follows.
        for (launcher.drives.found orelse &.{}) |drive| if (std.mem.eql(u8, drive.path, path)) switch (drive.found) {
            .medium => |found| if (launcher.discs.needs(found.medium)) return launcher.discs.take(drive),
            .unreadable, .unmounted => {},
        };
        try launcher.discs.pick(index, path, launcher.usableProgram());
    }

    /// Sets the option at `index` of the game's install options, for the next install.
    pub fn setOption(launcher: *Launcher, index: usize, value: Value) Allocator.Error!void {
        launcher.resuming = null;
        try launcher.discs.setOption(index, value);
    }

    /// Whether something can be added to the installation shown, now or once the player has given it.
    pub fn allowsCompletion(launcher: *const Launcher) bool {
        const known = launcher.state() orelse return false;
        return known.allowsCompletion() and launcher.game.completion != null;
    }

    /// Looks at the file or folder `path`, given for the medium `index` to add to the installation shown.
    pub fn pickAddedDisc(launcher: *Launcher, index: usize, path: []const u8) Allocator.Error!void {
        launcher.notice = null;
        try launcher.completion.discs.pick(index, path, launcher.usableOf(launcher.completingEngine()));
    }

    /// Whether everything that the player asked to add is there.
    pub fn canComplete(launcher: *const Launcher) Allocator.Error!bool {
        if (!launcher.allowsCompletion() or !launcher.canPick() or launcher.mayGet() or launcher.usableOf(launcher.completingEngine()) == null) return false;
        // What one that was stopped left may be in the folder.
        if (launcher.cleaning.items.len > 0) return false;
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        return try launcher.completion.request(memory.allocator()) != null;
    }

    /// Adds what the player gave to the installation shown, once its folder was looked at again.
    pub fn complete(launcher: *Launcher) Allocator.Error!void {
        if (!try launcher.canComplete()) return;
        const installed = launcher.installation().?;
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        const wanted = (try launcher.completion.request(memory.allocator())).?;
        try launcher.startCheck(checkCompletable, installed.folder, .{ .complete = .{ .id = installed.id, .request = undefined } }, .{launcher.game.room(wanted) +| destinations.margin});
        const checking = if (launcher.checking) |*checking| checking else return;
        checking.purpose.complete.request = (try launcher.completion.request(checking.job.arena())).?;
    }

    fn checkCompletable(job: *Check, game: *const Game, path: []const u8, needed: u64) Io.Cancelable!void {
        const answer = isCompletable(job, game, path, needed) catch |err| return failCheck(job, err);
        try job.send(.{ .completable = answer });
    }

    fn isCompletable(job: *Check, game: *const Game, path: []const u8, needed: u64) contract.InspectError!Completable {
        switch (try condition.look(job.arena(), job.io, game, path)) {
            .writable => {},
            .read_only => |err| return .{ .unwritable = err },
            .absent => |found| return if (found == .unreadable) .{ .unwritable = found.unreadable } else .absent,
        }
        if (try mark.isIn(job.io, path)) return .absent;
        const free = try disk.free(job.gpa, path) orelse return .yes;
        return if (free < needed) .{ .no_room = .{ .needed = needed, .free = free } } else .yes;
    }

    /// Empties the field of the medium `index`.
    pub fn clearDisc(launcher: *Launcher, index: usize) void {
        launcher.discs.clear(index);
    }

    /// Takes the disc in a drive, by its place in what the drives hold, for the field of its medium.
    pub fn takeDrive(launcher: *Launcher, index: usize) Allocator.Error!void {
        const found = launcher.drives.found orelse return;
        if (index < found.len) try launcher.discs.take(found[index]);
    }

    /// The medium that the install waits for, by its place in the game's `media`.
    pub fn awaited(launcher: *const Launcher) ?usize {
        const installing = launcher.installing orelse return null;
        if (installing.over or installing.job.isCanceled()) return null;
        return if (installing.flow.phase == .waiting) installing.flow.phase.waiting else null;
    }

    /// Looks in the drives while the player prepares an install, or while one waits for a disc, and at no
    /// other time: an install may be reading them.
    fn updateDrives(launcher: *Launcher) Allocator.Error!void {
        const waited = launcher.awaited();
        const starts = if (launcher.checking) |checking| checking.startsInstaller() else false;
        const prepares = (launcher.preparing or launcher.adding) and !starts and !launcher.installRuns();
        // What they held the last time may be gone.
        if (prepares and launcher.drives.isStopped() and launcher.drives.mounted != null) try launcher.offerDrives(&.{});
        if (!try launcher.drives.update(waited != null or prepares)) return;
        if (waited) |medium| {
            if (launcher.drives.pathOf(medium)) |path| try launcher.answerInstall(.{ .path = path });
        } else if (prepares) try launcher.offerDrives(launcher.drives.found orelse &.{});
    }

    fn offerDrives(launcher: *Launcher, found: []const Drive) Allocator.Error!void {
        if (launcher.preparing) return launcher.discs.offer(found);
        // A disc that is in its drive by chance isn't one the player wants to add again.
        const missing = if (launcher.installation()) |shown| shown.missing else return;
        var wanted: std.ArrayList(Drive) = .empty;
        defer wanted.deinit(launcher.gpa);
        for (found) |drive| {
            if (drive.found != .medium) continue;
            const medium = drive.found.medium.medium;
            const has_text = if (launcher.game.completion) |completion| completion.text_medium == medium else false;
            if (missing.isSet(medium) or (has_text and launcher.completion.text == .original)) try wanted.append(launcher.gpa, drive);
        }
        try launcher.completion.discs.offer(wanted.items);
    }

    /// Says what becomes of the text of the installation shown.
    pub fn setText(launcher: *Launcher, text: Completion.Text) Allocator.Error!void {
        launcher.completion.text = text;
        if (launcher.adding) if (launcher.drives.found) |found| try launcher.offerDrives(found);
    }

    /// Adds the installed game that was given for the medium `index`, as `pickFolder` does.
    pub fn addFromDisc(launcher: *Launcher, index: usize) Allocator.Error!void {
        const folder = switch (launcher.discs.status(index)) {
            .found => |found| if (found == .installed) found.installed else return,
            else => return,
        };
        if (!launcher.canPick()) return;
        try launcher.pickFolder(folder);
        launcher.discs.clear(index);
    }

    /// Finds a folder to propose for an install, unless there is one. Called while the player prepares it.
    pub fn proposeDestination(launcher: *Launcher) Allocator.Error!void {
        if (launcher.destination != null or !launcher.canPick()) return;
        const parent = if (launcher.games_folder) |folder| try launcher.gpa.dupe(u8, folder) else if (launcher.settings.folder) |data| try data.join(launcher.gpa, .games) else return;
        defer launcher.gpa.free(parent);
        try launcher.startCheck(checkProposal, parent, .{ .place = .{ .chosen = false } }, .{});
    }

    /// Forgets what the folder to install in was like, which may have changed since: one the player chose
    /// is looked at again, and another is proposed anew.
    pub fn refreshDestination(launcher: *Launcher) Allocator.Error!void {
        const destination = launcher.destination orelse return;
        if (destination.chosen) return launcher.pickDestination(destination.path);
        launcher.destination = null;
    }

    /// Looks at the folder `path`, to install the game in.
    pub fn pickDestination(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        launcher.resuming = null;
        try launcher.startCheck(checkPlace, path, .{ .place = .{ .chosen = true } }, .{});
    }

    /// Adds the game that the folder to install in holds already, as `pickFolder` does.
    pub fn addFromDestination(launcher: *Launcher) Allocator.Error!void {
        const destination = launcher.destination orelse return;
        if (destination.found != .game or !launcher.canPick()) return;
        try launcher.pickFolder(destination.path);
        launcher.destination = null;
    }

    /// Whether everything an install needs is there.
    pub fn canInstall(launcher: *const Launcher) Allocator.Error!bool {
        // A download may be about to put another engine in the place of this one.
        if (!launcher.canPick() or launcher.mayGet() or launcher.usableProgram() == null) return false;
        // What a copy left may be in the folder to install in, until it is deleted.
        if (launcher.cleaning.items.len > 0) return false;
        const destination = launcher.destination orelse return false;
        // What was wrong may be right by now: the folder is looked at again.
        if (destination.found == .game or destination.found == .reserved) return false;
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        return try launcher.discs.request(memory.allocator()) != null;
    }

    /// When an install that the player asks for now would start.
    pub const InstallStart = enum {
        /// Something is missing that the player has to give.
        never,
        now,
        /// By itself, once what is on its way is there.
        later,
    };

    pub fn installStart(launcher: *const Launcher) Allocator.Error!InstallStart {
        if (try launcher.canInstall()) return .now;
        return if (launcher.hasInstallNeeds() and launcher.isInstallHeld()) .later else .never;
    }

    /// Whether the player gave all that an install needs from them, as far as the launcher can tell.
    fn hasInstallNeeds(launcher: *const Launcher) bool {
        const destination = launcher.destination orelse return false;
        return destination.found != .game and destination.found != .reserved and launcher.discs.arePromising();
    }

    /// Whether what holds back an install ends by itself.
    fn isInstallHeld(launcher: *const Launcher) bool {
        if (launcher.copying != null or launcher.deleting != null or launcher.installRuns() or launcher.gameRuns()) return false;
        const checks = if (launcher.checking) |checking| checking.unpacking else false;
        return checks or launcher.mayGet() or launcher.removing != null or launcher.cleaning.items.len > 0 or launcher.discs.isLooking();
    }

    /// Installs the game from the discs the player gave, in the folder shown. When something that the
    /// install needs is on its way, it starts by itself later.
    pub fn install(launcher: *Launcher) Allocator.Error!void {
        switch (try launcher.installStart()) {
            .never => {},
            .now => try launcher.prepareInstall(),
            .later => launcher.install_waits = true,
        }
    }

    /// Gives up an install that waits.
    pub fn stopWaiting(launcher: *Launcher) void {
        launcher.install_waits = false;
        launcher.discs.copied = .empty;
    }

    /// Starts the install that waits, once it can. One whose engine couldn't be had goes on waiting: the
    /// player may give another.
    fn updateWaiting(launcher: *Launcher) Allocator.Error!void {
        if (!launcher.install_waits) return;
        if (try launcher.canInstall()) {
            launcher.install_waits = false;
            try launcher.prepareInstall();
            launcher.discs.copied = .empty;
            return;
        }
        // A disc was found to be wrong, or a second one is needed: the player sees it on the screen.
        const lacks_engine = launcher.usableProgram() == null;
        const checks = launcher.checking != null;
        if (!launcher.hasInstallNeeds() or !(lacks_engine or checks or launcher.isInstallHeld())) launcher.stopWaiting();
    }

    /// Looks at the folder shown again, makes it if it isn't there, and then starts the installer.
    fn prepareInstall(launcher: *Launcher) Allocator.Error!void {
        try launcher.startCheck(checkInstall, launcher.destination.?.path, .{ .place = .{ .chosen = launcher.destination.?.chosen } }, .{});
        const checking = if (launcher.checking) |*checking| checking else return;
        checking.purpose = .{ .install = (try launcher.discs.request(checking.job.arena())).? };
    }

    /// Whether the install of the installation `id` can be taken up again.
    pub fn canResume(launcher: *const Launcher, id: []const u8) bool {
        const installed = launcher.library.find(id) orelse return false;
        return installed.incomplete and launcher.canPick();
    }

    /// Takes up the install of the installation `id`, which goes over what is in its folder: gives the
    /// discs it had again, and its folder. With `starts`, the install then starts by itself, unless
    /// something it needs is missing, such as a disc that is gone. The player gives that, and starts it.
    pub fn resumeInstall(launcher: *Launcher, id: []const u8, starts: bool) Allocator.Error!void {
        if (!launcher.canResume(id)) return;
        // The entry's own id, which lives as long as the list.
        const installed = launcher.library.find(id).?;
        launcher.notice = null;
        if (!std.mem.eql(u8, launcher.installation().?.id, installed.id)) try launcher.select(installed.id);
        launcher.discs.reset();
        // Its version reads the discs too. One that is gone leaves the install without an engine.
        launcher.install_version = installed.pinned;
        launcher.install_follows = false;
        for (0..launcher.game.options.len) |index| if (try launcher.library.installOptionOf(installed.id, index)) |value| try launcher.discs.setOption(index, value);
        for (installed.discs, 0..) |disc, index| if (disc) |path| try launcher.discs.pick(index, path, launcher.usableProgram());
        launcher.destination = null;
        try launcher.startCheck(checkPlace, installed.folder, .{ .place = .{ .chosen = false } }, .{});
        launcher.resuming = if (starts) installed.id else null;
    }

    /// Starts the install that is taken up, once all it needs was looked at.
    fn goOnResuming(launcher: *Launcher) Allocator.Error!void {
        const id = launcher.resuming orelse return;
        if (launcher.checking != null or launcher.surveying != null or launcher.discs.isLooking() or launcher.cleaning.items.len > 0) return;
        // A disc that is missing may be in a drive, which hasn't answered yet.
        if (launcher.drives.mounted != null and launcher.drives.found == null) {
            var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
            defer memory.deinit();
            if (try launcher.discs.request(memory.allocator()) == null) return;
        }
        launcher.resuming = null;
        const shown = launcher.installation() orelse return;
        const destination = launcher.destination orelse return;
        if (!shown.incomplete or !std.mem.eql(u8, shown.id, id) or !std.mem.eql(u8, shown.folder, destination.path)) return;
        // It is empty when that install stopped before it wrote anything.
        if (destination.found != .unfinished and destination.found != .free) return;
        if (destination.found == .unfinished) try launcher.passOverCopied(shown);
        try launcher.install();
        // The install that starts knows them by now.
        if (!launcher.install_waits) launcher.discs.copied = .empty;
    }

    /// Doesn't ask again for the discs that the install of `known` had copied whole, when they aren't where
    /// they were: in the only drive there is, another one may have taken their place.
    fn passOverCopied(launcher: *Launcher, known: library.Installation) Allocator.Error!void {
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        const arena = memory.allocator();
        if (try launcher.discs.request(arena) != null) return;
        const used = launcher.installer() orelse return;
        const name = try nameOf(arena, used);
        for (known.whole, 0..) |by, medium| {
            const holds_it = launcher.discs.status(medium);
            if (holds_it == .found and holds_it.found == .medium) continue;
            if (std.mem.eql(u8, by orelse continue, name)) launcher.discs.copied.set(medium);
        }
        if (try launcher.discs.request(arena) == null) launcher.discs.copied = .empty;
    }

    /// Asks the install to stop. It is over once the installer has.
    pub fn cancelInstall(launcher: *Launcher) void {
        if (launcher.installRuns()) launcher.installing.?.job.cancel();
    }

    /// Answers the install that waits for a medium: where it is, or that it goes on without.
    pub fn answerInstall(launcher: *Launcher, answer: installs.Answer) Allocator.Error!void {
        const installing = if (launcher.installing) |*installing| installing else return;
        if (installing.flow.phase != .waiting) return;
        installing.job.answer(switch (answer) {
            .path => |path| .{ .path = try installing.job.arena().dupe(u8, path) },
            .without => .without,
            // The launcher's own.
            .noted => unreachable,
        });
        installing.flow.answered();
    }

    fn forgetInstall(launcher: *Launcher) void {
        const installing = if (launcher.installing) |*installing| installing else return;
        installing.job.destroy();
        installing.flow.deinit();
        launcher.installing = null;
    }

    /// What `destinations` needs to know, in `arena`.
    fn questionFor(launcher: *const Launcher, arena: Allocator) Allocator.Error!destinations.Question {
        const request = try launcher.discs.request(arena);
        return .{ .game = launcher.game, .data = launcher.settings.folder, .room = if (request) |given| launcher.game.room(given) else null };
    }

    fn checkProposal(job: *Check, question: destinations.Question, parent: []const u8) Io.Cancelable!void {
        const path = destinations.propose(job.arena(), job.io, question, parent) catch |err| return failCheck(job, err);
        return checkPlace(job, question, path);
    }

    fn checkPlace(job: *Check, question: destinations.Question, path: []const u8) Io.Cancelable!void {
        const found = destinations.look(job.arena(), job.io, question, path) catch |err| return failCheck(job, err);
        try job.send(.{ .place = .{ .path = path, .found = found } });
    }

    fn checkInstall(job: *Check, question: destinations.Question, path: []const u8) Io.Cancelable!void {
        const ready = destinations.prepare(job.arena(), job.io, question, path) catch |err| return failCheck(job, err);
        try job.send(.{ .prepared = ready });
    }

    fn failCheck(job: *Check, err: contract.InspectError) Io.Cancelable!void {
        switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => try job.send(.{ .failed = err }),
        }
    }

    /// Makes the file at `path` the engine: a program, which is asked for its version and stays where
    /// it is, or an archive, whose engine is added to the store. A download goes on until it is.
    pub fn pickEngine(launcher: *Launcher, path: []const u8) Allocator.Error!void {
        // An archive is compared with its release only where the launcher may go on the network by
        // itself.
        const network = if (launcher.preferences().check_updates) launcher.network else null;
        try launcher.startCheck(checkEngine, path, .engine, .{ launcher.settings.folder, network });
    }

    /// Stops looking at what the player picked, or adding the archive that it is. It is over a moment
    /// later, and changes nothing.
    pub fn cancelCheck(launcher: *Launcher) void {
        if (launcher.checking) |checking| checking.job.cancel();
    }

    /// Whether to offer the player to stop the check that runs: an archive takes its time, and so does a
    /// folder on a disk that is slow to answer.
    pub fn isCheckLong(launcher: *const Launcher) bool {
        const checking = launcher.checking orelse return false;
        return checking.unpacking or checking.since.untilNow(launcher.io, .awake).nanoseconds >= Checking.patience.nanoseconds;
    }

    /// Runs `work` with the job, the game, the path, and `more`.
    fn startCheck(launcher: *Launcher, comptime work: anytype, given: []const u8, purpose: Purpose, more: anytype) Allocator.Error!void {
        if (!launcher.canPick()) return;
        launcher.notice = null;
        const job: *Check = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const path = try job.arena().dupe(u8, given);
        // What a folder to install in is looked at with, or else the game alone.
        const about = if (@typeInfo(@TypeOf(work)).@"fn".param_types[1].? == destinations.Question) try launcher.questionFor(job.arena()) else launcher.game;
        if (!try launcher.started(job, work, .{ about, path } ++ more)) return;
        launcher.checking = .{ .job = job, .path = path, .purpose = purpose, .since = .now(launcher.io, .awake) };
    }

    fn checkFolder(job: *Check, game: *const Game, path: []const u8) Io.Cancelable!void {
        const looked = lookIn(job, game, path) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
        try job.send(.{ .folder = looked });
    }

    fn lookIn(job: *Check, game: *const Game, path: []const u8) contract.InspectError!Looked {
        const inspection = try game.inspect(job.arena(), job.io, path, null);
        if (inspection != .installed) return .{ .inspection = inspection, .condition = null, .beside = null };
        return .{
            .inspection = inspection,
            .condition = try condition.look(job.arena(), job.io, game, inspection.installed),
            .unfinished = try mark.isIn(job.io, inspection.installed),
            .origin = try disk.originAt(job.io, inspection.installed),
            .missing = try missingIn(job.io, game, inspection.installed),
            .beside = try besides.find(job.arena(), job.io, game, inspection.installed),
        };
    }

    /// The media whose part isn't in the folder of the game.
    fn missingIn(io: Io, game: *const Game, folder: []const u8) Io.Cancelable!contract.MediaSet {
        return if (game.completion) |completion| completion.missing(io, folder) else .empty;
    }

    fn checkEngine(job: *Check, game: *const Game, path: []const u8, data: ?DataFolder, network: ?fetch.Network) Io.Cancelable!void {
        if (try archives.isMeant(job.io, path)) {
            try job.send(.unpacking);
            const outcome = import(job, game.engine, path, data) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => return job.send(.{ .archive_failed = err }),
            };
            try job.send(.{ .archive = outcome });
            const added = switch (outcome) {
                .added => |added| added,
                .refused => return,
            };
            const official = compareOfficial(job, game.engine, path, network orelse return, added.version) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => Official{ .version = added.version, .verdict = .{ .uncompared = err } },
            };
            return job.send(.{ .official = official });
        }
        const answer = engines.ask(job.arena(), job.io, game, path) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
        try job.send(.{ .engine = answer });
    }

    /// Compares the archive at `path`, of `version` for this machine, with the checksums of its release.
    fn compareOfficial(job: *Check, of: *const engines.Engine, path: []const u8, network: fetch.Network, version: engines.Version) !Official {
        const arena = job.arena();
        const none: Official = .{ .version = version, .verdict = .{ .uncompared = null } };
        const release = try updates.askFor(arena, network, of, version) orelse return none;
        // By the name of the official archive: the player may have renamed theirs.
        const archive = try release.archive(arena, of, .host) orelse return none;
        const checksums = try release.checksums(arena, of) orelse return none;
        const list = try network.read(arena, .{ .url = checksums.url, .limit = downloads.longest_checksums });
        const expected = releases.digestIn(list, archive.name) orelse return none;
        const file = try Io.Dir.cwd().openFile(job.io, path, .{});
        defer file.close(job.io);
        const same = std.mem.eql(u8, &try downloads.digestOf(job.io, file), &expected);
        return .{ .version = version, .verdict = if (same) .matches else .differs };
    }

    /// Adds the engine in the archive at `path` to the store.
    fn import(job: *Check, engine_of_game: *const engines.Engine, path: []const u8, data: ?DataFolder) !stores.Outcome {
        const store: Store = try .in(data orelse return error.NoFolder, job.arena());
        const file = try Io.Dir.cwd().openFile(job.io, path, .{});
        defer file.close(job.io);
        return stores.add(job.arena(), job.io, store, engine_of_game, .host, file);
    }

    /// Sets what the installation shown is started with. Does nothing when the option doesn't take it.
    pub fn setLaunchOption(launcher: *Launcher, option: *const launch_options.Option, value: Value) Allocator.Error!void {
        const installed = launcher.installation() orelse return;
        if (option.refusal(value) != null) return;
        launcher.notice = null;
        launcher.library.setOption(installed.id, option, value) catch |err| return launcher.report(.{ .not_kept = err });
        if (option.lasts == .installation) try launcher.keep();
        if (option.names_mods and launcher.namesMods()) try launcher.readMods();
    }

    /// Whether the launch options of the installation shown name mods, for `missingMods`.
    pub fn namesMods(launcher: *const Launcher) bool {
        const installed = launcher.installation() orelse return false;
        return for (installed.options) |one| {
            if (one.option.names_mods) break true;
        } else false;
    }

    /// The mods that the launch options name and that aren't in the game's folder, in `arena`: the
    /// engine skips them, and says so only in its log. None until the folder has been read. A path is one to another place, which only the engine looks at.
    pub fn missingMods(launcher: *const Launcher, arena: Allocator) Allocator.Error![]const []const u8 {
        const list = launcher.mods() orelse return &.{};
        if (!list.isRead() or list.stale or list.unread != null) return &.{};
        var missing: std.ArrayList([]const u8) = .empty;
        for (launcher.installation().?.options) |one| {
            if (!one.option.names_mods) continue;
            if (one.option.idle_with) |other| if (launch_options.valueOf(launcher.installation().?.options, other).toggle) continue;
            var names = typed.names(one.value.text);
            while (names.next()) |name| {
                const there = for (list.listing.mods) |mod| {
                    if (std.ascii.eqlIgnoreCase(mod.name, name)) break true;
                } else false;
                if (there or std.mem.findAny(u8, name, "/\\") != null) continue;
                try missing.append(arena, name);
            }
        }
        return missing.items;
    }

    /// Asks the engine to list `what`, which is one of the game's `listings`. Does nothing when the
    /// game can't be played.
    pub fn startListing(launcher: *Launcher, what: *const listings.Description) Allocator.Error!void {
        if (!launcher.canPlay()) return;
        launcher.closeListing();
        launcher.notice = null;
        const job: *listings.Listing = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const arena = job.arena();
        const program = try arena.dupe(u8, launcher.engine().?.program);
        const folder = try arena.dupe(u8, launcher.installation().?.folder);
        const argv = try std.mem.concat(arena, []const u8, &.{ &.{program}, try what.arguments(arena, folder) });
        if (!try launcher.started(job, listings.run, .{argv})) return;
        launcher.listing = .{ .job = job, .what = what };
    }

    /// Stops showing what the engine lists. One that runs is stopped, and is over a moment later.
    pub fn closeListing(launcher: *Launcher) void {
        const listing = launcher.listing orelse return;
        if (listing.runs()) return listing.job.cancel();
        listing.job.destroy();
        launcher.listing = null;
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
            .argv = try std.mem.concat(arena, []const u8, &.{ &.{program}, try installed.game.arguments(arena, folder, installed.options) }),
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
        if (!try launcher.started(job, launch.run, .{command})) return;
        launcher.playing = job;
    }

    /// Takes in what happened since the last call. Called at each frame, and when there is no frame
    /// to draw.
    pub fn update(launcher: *Launcher) Allocator.Error!void {
        if (launcher.surveying) |surveying| {
            while (surveying.next()) |event| switch (event) {
                // The player may have changed the list since.
                .folder => |looked| if (launcher.library.find(looked.id)) |installed| {
                    if (std.mem.eql(u8, installed.folder, looked.path)) {
                        try launcher.library.setCondition(looked.id, looked.condition);
                        launcher.library.setOrigin(looked.id, looked.origin);
                        launcher.library.setMissing(looked.id, looked.missing);
                        // The settings may have missed it. One that they alone say so of stays so: the
                        // launcher may have stopped before it wrote in the folder.
                        if (looked.unfinished and !installed.incomplete) {
                            if (launcher.library.setIncomplete(looked.id, true)) |_| try launcher.keep() else |err| try launcher.report(.{ .not_kept = err });
                        }
                    }
                },
                .engine => |asked| {
                    const changed = launcher.engines.answered(asked.id, asked.answer) catch |err| {
                        try launcher.report(.{ .not_kept = err });
                        continue;
                    };
                    if (changed) try launcher.keep();
                },
                .origin => |found| {
                    if (launcher.library.find(found.id)) |installed| try launcher.noteDownload(installed, found.origin.name, found.origin.repository);
                    surveying.answer({});
                },
                .mended => |id| for (launcher.mod_lists.items) |list| if (std.mem.eql(u8, list.id, id)) {
                    list.stale = true;
                    if (list == launcher.mods()) try launcher.readMods();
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
            // The player looks at their mods: which have a newer version is told, if the launcher may ask.
            if (launcher.begun and launcher.catalogue.isNew() and launcher.preferences().check_updates) try launcher.lookInCatalogue(false);
        }
        try launcher.catalogue.update();
        if (launcher.checking) |*checking| {
            // What the events point at is the job's. An install starts once nothing else reads the drives.
            const drives_read = !launcher.drives.isStopped();
            while (if (checking.startsInstaller() and drives_read) null else checking.job.next()) |event| {
                if (checking.job.isCanceled()) {
                    // The player doesn't want it any more. A folder made for an install goes.
                    if (event == .prepared and event.prepared == .ready and event.prepared.ready.made) destinations.discard(launcher.io, checking.path);
                    continue;
                }
                switch (event) {
                    .unpacking => checking.unpacking = true,
                    .archive => |outcome| try launcher.tookArchive(checking.path, outcome),
                    .archive_failed => |err| try launcher.report(.{ .import_failed = .{ .file = std.fs.path.basename(checking.path), .err = err } }),
                    .official => |official| try launcher.tookOfficial(checking.path, official),
                    .folder => |looked| try launcher.tookFolder(checking.path, checking.purpose, looked),
                    .engine => |answer| try launcher.tookEngine(checking.path, answer),
                    .place => |place| try launcher.tookPlace(place.path, checking.purpose.place.chosen, place.found),
                    .prepared => |ready| switch (ready) {
                        .refused => |found| try launcher.tookPlace(checking.path, if (launcher.destination) |shown| shown.chosen else true, found),
                        .ready => |folder| try launcher.startInstall(checking.purpose.install, checking.path, folder),
                    },
                    .completable => |answer| try launcher.tookCompletable(checking.purpose.complete.id, checking.path, checking.purpose.complete.request, answer),
                    .failed => |err| try launcher.report(.{ .no_thread = err }),
                }
            }
            if (checking.job.isOver()) {
                checking.job.destroy();
                launcher.checking = null;
            }
        }
        if (launcher.getting) |*getting| {
            while (getting.job.next()) |event| switch (event) {
                .step => |step| getting.step = step,
                .progress => |progress| getting.progress = progress,
                .found => |release| {
                    try launcher.news.take(launcher.game.engine, .{ .release = release }, getting.prereleases);
                },
                .added => |added| if (!getting.job.isCanceled()) {
                    try launcher.noteEngine(strings.launcher_log.added, added.version);
                    const shown = if (launcher.installation()) |installed| installed.id else null;
                    if (getting.version != null) {
                        if (launcher.engines.add(launcher.game.engine, .managed, added.program, added.version)) |_| try launcher.keep() else |err| try launcher.report(.{ .not_kept = err });
                    } else if (launcher.useEngine(.managed, added.program, added.version, launcher.unlessPinned(getting.id orelse shown))) |_| {
                        getting.updated = true;
                        try launcher.keep();
                    } else |err| try launcher.report(.{ .not_kept = err });
                } else {
                    // Too late to stop it: it is on this machine, so the list has it.
                    if (launcher.engines.add(launcher.game.engine, .managed, added.program, added.version)) |_| try launcher.keep() else |err| try launcher.report(.{ .not_kept = err });
                },
                .failed => |problem| if (!getting.job.isCanceled()) {
                    // The release was taken back: GitHub is asked again the next time.
                    if (problem == .download_failed and problem.download_failed == error.NotFound) {
                        launcher.news.forget();
                        launcher.news.answered = null;
                    }
                    try launcher.report(problem);
                },
            };
            if (getting.job.isOver()) {
                const updated = getting.updated;
                getting.job.destroy();
                launcher.getting = null;
                if (updated) launcher.tidy_due = true;
            }
        }
        if (launcher.installing) |*installing| if (!installing.over) try launcher.followInstall(installing);
        if (launcher.looking) |looking| {
            while (looking.job.next()) |found| {
                try launcher.news.take(launcher.game.engine, found, looking.prereleases);
                launcher.automatic_due = true;
            }
            if (looking.job.isOver()) {
                looking.job.destroy();
                launcher.looking = null;
            }
        }
        try launcher.own.update();
        if (launcher.look_due and launcher.looking == null and launcher.own.looking == null and launcher.getting == null) {
            launcher.look_due = false;
            if (launcher.preferences().check_updates) {
                try launcher.lookForLauncher();
                try launcher.lookForUpdates();
            }
        }
        try launcher.followRemoval();
        if (launcher.managed_due and launcher.canGet()) {
            launcher.managed_due = false;
            try launcher.getLatest();
        }
        // Not while the older version still reads a disc.
        if (launcher.tidy_due and launcher.canChangeEngines()) {
            launcher.tidy_due = false;
            try launcher.tidy();
        }
        if (launcher.automatic_due and launcher.preferences().automatic_updates) if (launcher.offer()) |found| {
            // The player who went back stays there, even when a later version comes out.
            const held_back = found.kind != .update or launcher.engines.left(launcher.game.engine) != null;
            if (!held_back) {
                const before = launcher.getting != null;
                try launcher.updateEngine();
                if (!before) launcher.unasked();
            }
        };
        try launcher.followCopy();
        try launcher.updateDrives();
        try launcher.followDelete();
        try launcher.followModChange();
        var index: usize = 0;
        while (index < launcher.cleaning.items.len) {
            const cleaning = launcher.cleaning.items[index];
            while (cleaning.job.next()) |event| try launcher.tookCleaning(cleaning, event);
            if (cleaning.job.isOver()) {
                cleaning.job.destroy();
                _ = launcher.cleaning.swapRemove(index);
            } else index += 1;
        }
        if (launcher.listing) |*listing| {
            while (listing.job.next()) |event| switch (event) {
                .answer => |answer| listing.answer = answer,
                .failed => |err| listing.failed = err,
            };
            if (listing.job.isCanceled() and listing.job.isOver()) {
                listing.job.destroy();
                launcher.listing = null;
            }
        }
        try launcher.discs.update(launcher.usableProgram());
        try launcher.updateWaiting();
        try launcher.completion.discs.update(launcher.usableOf(launcher.completingEngine()));
        try launcher.goOnResuming();
        if (launcher.playing) |playing| {
            // Its last event says that the game doesn't run any more, so nothing may say that it does once
            // the window is told. The job is over in a moment.
            var ended_now = false;
            while (playing.next()) |event| switch (event) {
                .started => {
                    launcher.turn = .started;
                    try launcher.noteEngine(strings.launcher_log.game_started, launcher.engine().?.version);
                    // The options for this start don't go on to the next.
                    try launcher.library.forgetStart(launcher.installation().?.id);
                    try launcher.notePlayed();
                    // A game that ended at once says so at the next call: the window is told of both.
                    break;
                },
                .ended => |ended| {
                    ended_now = true;
                    launcher.turn = .ended;
                    try launcher.note(strings.launcher_log.game_ended, .{});
                    if (!ended.success()) try launcher.gameFailed(ended);
                },
                .unstartable => |err| {
                    ended_now = true;
                    try launcher.report(.{ .game_unstartable = .{ .program = launcher.engine().?.program, .err = err } });
                },
            };
            if (ended_now or playing.isOver()) {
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
        try launcher.followLeftInstall();
        try launcher.goOnStarting();
    }

    /// Takes in what the copy did.
    /// Looks whether the install that an earlier launcher left running has ended.
    fn followLeftInstall(launcher: *Launcher) Allocator.Error!void {
        const pace = if (launcher.left_installing) |*pace| pace else return;
        if (!pace.due(launcher.io) or isHeldIn(launcher.io, launcher.settings.folder.?.path, .installing)) return;
        launcher.left_installing = null;
        try launcher.note(strings.launcher_log.install_left_ended, .{});
    }

    fn followCopy(launcher: *Launcher) Allocator.Error!void {
        const copying = if (launcher.copying) |*copying| copying else return;
        while (copying.job.next()) |event| switch (event) {
            .progress => |progress| copying.progress = progress,
            .making => |folder| {
                // The work waits for the answer, so its memory is free to use.
                copying.noted = try launcher.noteMaking(copying.job.arena(), folder);
                copying.job.answer({});
            },
            .done => |made| try launcher.tookCopy(copying.*, made.folder, made.origin),
            .no_room => |room| try launcher.report(.{ .no_room = .{ .folder = copying.parent, .needed = room.needed, .free = room.free } }),
            .failed => |failed| try launcher.report(.{ .copy_failed = .{ .path = failed.path, .err = failed.err } }),
            .left => |folder| {
                copying.left = true;
                try launcher.report(.{ .copy_left = folder });
            },
        };
        if (copying.job.isOver()) {
            // One that is left is tried again at the next start.
            if (copying.noted) |id| if (!copying.left) try launcher.forgetLeftover(id);
            copying.job.destroy();
            launcher.copying = null;
        }
    }

    /// Takes in what the deletion did.
    fn followDelete(launcher: *Launcher) Allocator.Error!void {
        const deleting = launcher.deleting orelse return;
        while (deleting.job.next()) |event| try launcher.tookDelete(deleting, event);
        if (!deleting.job.isOver()) return;
        deleting.job.destroy();
        launcher.deleting = null;
    }

    /// Takes in what the change of the mods did, and starts the next one that is due.
    fn followModChange(launcher: *Launcher) Allocator.Error!void {
        const changing = if (launcher.changing_mods) |*changing| changing else return;
        var added: ?[]const u8 = null;
        while (changing.job.next()) |event| added = try launcher.tookMod(changing, event) orelse added;
        if (!changing.job.isOver()) return;
        const job = changing.job;
        defer job.destroy();
        launcher.changing_mods = null;
        try launcher.getNext();
        // Not before the last.
        try launcher.readMods();
        // The player sees the new one.
        if (added) |name| if (launcher.mods()) |list| try list.choose(name);
    }

    /// Takes in what the removal of versions of the engine did.
    fn followRemoval(launcher: *Launcher) Allocator.Error!void {
        const removing = launcher.removing orelse return;
        while (removing.job.next()) |event| try launcher.tookRemoval(removing.asked, event);
        if (!removing.job.isOver()) return;
        removing.job.destroy();
        launcher.removing = null;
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
                        if (there == null) launcher.library.relocate(id, folder, null) catch |err| return launcher.report(.{ .not_kept = err });
                        break :id id;
                    },
                    .add, .engine, .place, .install, .complete => id: {
                        launcher.library.add(.{
                            .game = launcher.game,
                            .folder = folder,
                            .made = null,
                            .engine = if (launcher.engine()) |installed| switch (installed.kind) {
                                .external => installed.id,
                                .managed => null,
                            } else null,
                        }) catch |err| return launcher.report(.{ .not_kept = err });
                        break :id launcher.installation().?.id;
                    },
                };
                // The folder tells, whatever became of the one before: a game of the player's there is
                // never one to install over.
                if (launcher.library.find(id).?.incomplete != looked.unfinished) launcher.library.setIncomplete(id, looked.unfinished) catch |err| return launcher.report(.{ .not_kept = err });
                try launcher.shownChanged();
                if (looked.condition) |found| try launcher.library.setCondition(id, found);
                launcher.library.setOrigin(id, looked.origin);
                launcher.library.setMissing(id, looked.missing);
                try launcher.keep();
                if (looked.beside) |found| try launcher.noticeBeside(found, there == null and purpose != .locate);
            },
            .missing => |file| try launcher.report(.{ .file_missing = .{ .folder = path, .file = file } }),
            .medium => |found| try launcher.report(.{ .disc_files = .{ .folder = path, .medium = launcher.game.media[found.medium].name } }),
            // A file isn't a folder.
            .no_folder, .nothing => try launcher.report(.{ .no_folder = path }),
            .unreadable => |err| try launcher.report(.{ .folder_unreadable = .{ .folder = path, .err = err } }),
        }
    }

    /// Has the player asked about the engine that came with the installation shown, which is `new` to the
    /// list or not. One that has an engine already isn't asked about again.
    fn noticeBeside(launcher: *Launcher, found: besides.Beside, new: bool) Allocator.Error!void {
        if (launcher.engine()) |playing| {
            if (!new and (playing.answer == null or playing.isUsable())) return;
            if (playing.isUsable()) {
                if (try paths.same(launcher.gpa, playing.program, found.program)) return;
                // It is of no use, and the player's own copy is.
                if (playing.kind == .external and found.answer != .version) return;
            }
        }
        // The launcher looks after this one already.
        for (launcher.engines.items.items) |known| {
            if (known.kind == .managed and try paths.same(launcher.gpa, known.program, found.program)) return;
        }
        _ = launcher.beside_memory.reset(.retain_capacity);
        launcher.beside = try found.dupe(launcher.beside_memory.allocator());
    }

    fn tookPlace(launcher: *Launcher, path: []const u8, chosen: bool, found: destinations.Found) Allocator.Error!void {
        // The path may be the one that is there.
        const kept = try launcher.gpa.dupe(u8, path);
        defer launcher.gpa.free(kept);
        _ = launcher.destination_memory.reset(.retain_capacity);
        launcher.destination = .{ .path = try launcher.destination_memory.allocator().dupe(u8, kept), .chosen = chosen, .found = found };
    }

    /// Starts the installer, in the folder `path`, which is as `prepared` says. The installation is on the list, marked as incomplete and saved,
    /// before the installer runs: whatever stops it, the mark stays.
    fn startInstall(launcher: *Launcher, request: contract.Request, path: []const u8, prepared: destinations.Prepared) Allocator.Error!void {
        const there = try launcher.library.at(launcher.game, path);
        // Installed again, an installation stays on its version, unless the player chose another one.
        const pinned = launcher.install_version orelse if (launcher.install_follows) null else if (there) |known| known.pinned else null;
        const kept = if (pinned) |version| launcher.engines.at(launcher.game.engine, version) else null;
        const used = if (kept != null and kept.?.isUsable()) kept.? else launcher.installer().?;
        const job: *installs.Install = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        const arena = job.arena();
        var command = try launcher.commandFor(arena, used, request, path, false);
        const folder = command.order.folder;
        // What the settings know of an install that stopped is of the folder it was in.
        if (there) |known| if (prepared.unfinished) {
            command.order.whole = try launcher.wholeOf(arena, known, command.engine, command.order.request);
        };
        const engine_id: ?[]const u8 = switch (used.kind) {
            .external => used.id,
            // It follows the version in use, or stays on one.
            .managed => null,
        };

        const shown = launcher.installation();
        command.order.unfinished = prepared.unfinished;
        const id = launcher.markIncomplete(there, folder, prepared, engine_id, pinned, command.order.request) catch |err| {
            launcher.unmark(shown, there);
            if (prepared.made) destinations.discard(launcher.io, folder);
            try launcher.shownChanged();
            try launcher.report(.{ .install_unkept = err });
            return job.destroy();
        };
        try launcher.shownChanged();
        // The folder was tried, and the mark says the rest.
        try launcher.library.setCondition(id, .writable);
        launcher.library.setOrigin(id, prepared.origin);
        try launcher.runInstall(job, command, id);
    }

    /// Starts adding to the installation `id`, in the folder `path`. It gets no mark: the game's
    /// description never leaves it in a state that can't be played.
    fn tookCompletable(launcher: *Launcher, id: []const u8, path: []const u8, request: contract.Request, answer: Completable) Allocator.Error!void {
        switch (answer) {
            .yes => {},
            .no_room => |room| return launcher.report(.{ .no_room_to_add = .{ .folder = path, .needed = room.needed, .free = room.free } }),
            .unwritable => |err| return launcher.report(.{ .no_folder_to_add = .{ .folder = path, .err = err } }),
            .absent => return launcher.report(.{ .no_folder_to_add = .{ .folder = path, .err = null } }),
        }
        const used = launcher.engineOf(launcher.library.find(id)).?;
        const job: *installs.Install = try .create(launcher.gpa, launcher.io, launcher.wake);
        errdefer job.destroy();
        try launcher.runInstall(job, try launcher.commandFor(job.arena(), used, request, path, true), id);
    }

    /// Starts `job` in place of the last one.
    fn runInstall(launcher: *Launcher, job: *installs.Install, command: installs.Command, id: []const u8) Allocator.Error!void {
        const kept = try job.arena().dupe(u8, id);
        launcher.forgetInstall();
        if (!try launcher.started(job, installs.run, .{command})) return;
        if (command.completes) try launcher.note(strings.launcher_log.completing, .{ .folder = command.order.folder }) else try launcher.note(strings.launcher_log.installing, .{ .folder = command.order.folder });
        launcher.installing = .{ .job = job, .flow = .{ .gpa = launcher.gpa }, .id = kept, .folder = command.order.folder, .completes = command.completes, .engine = command.engine };
    }

    /// What an install or a completion is given, with a copy of `request` in `arena`.
    fn commandFor(launcher: *const Launcher, arena: Allocator, used: engines.Installed, request: contract.Request, path: []const u8, completes: bool) Allocator.Error!installs.Command {
        const folder = try arena.dupe(u8, path);
        const sources = try arena.dupe(contract.Request.Source, request.sources);
        for (sources) |*source| source.path = try arena.dupe(u8, source.path);
        var given = request;
        given.sources = sources;
        if (request.translation) |translation| given.translation = try arena.dupe(u8, translation);
        return .{
            .game = launcher.game,
            .order = .{ .request = given, .engine = try arena.dupe(u8, used.program), .folder = folder },
            .engine = try nameOf(arena, used),
            .logs = if (launcher.settings.folder) |data| try data.join(arena, .logs) else null,
            .completes = completes,
            .held = if (launcher.settings.folder) |data| data.path else null,
        };
    }

    /// An engine with its version, for the log and the settings of an install.
    fn nameOf(arena: Allocator, used: engines.Installed) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "{s} {f}", .{ used.engine.name, used.version });
    }

    /// The media that the install of `known` which stopped had copied whole, with the same version of the
    /// engine: those in `request` that are given from the same paths, and those it does without.
    fn wholeOf(launcher: *Launcher, arena: Allocator, known: library.Installation, engine_name: []const u8, request: contract.Request) Allocator.Error![]const usize {
        if (!known.incomplete) return &.{};
        // A translation may have replaced files of theirs. Only another one can go over it.
        for (known.game.options, 0..) |option, index| if (option.what == .translation) {
            if (request.translation == null and try launcher.library.installOptionOf(known.id, index) != null) return &.{};
        };
        var whole: std.ArrayList(usize) = .empty;
        for (request.sources) |source| {
            if (source.medium >= @min(known.whole.len, known.discs.len)) continue;
            const by = known.whole[source.medium] orelse continue;
            const before = known.discs[source.medium] orelse continue;
            if (std.mem.eql(u8, by, engine_name) and std.mem.eql(u8, before, source.path)) try whole.append(arena, source.medium);
        }
        for (known.whole, 0..) |by, medium| {
            if (request.copied.isSet(medium) and std.mem.eql(u8, by orelse continue, engine_name)) try whole.append(arena, medium);
        }
        return whole.items;
    }

    /// Puts the installation on the list with its mark, or marks `there`, the one that is in the folder
    /// already, and saves the list, with the discs that the install is given. Returns its id.
    fn markIncomplete(launcher: *Launcher, there: ?library.Installation, folder: []const u8, prepared: destinations.Prepared, engine_id: ?[]const u8, pinned: ?engines.Version, request: contract.Request) ![]const u8 {
        if (there) |known| {
            try launcher.library.select(known.id);
            // A folder that was there keeps what is known of who made it.
            if (prepared.made) try launcher.library.relocate(known.id, folder, prepared.origin);
            if (pinned) |version| try launcher.library.pin(known.id, version) else try launcher.library.setEngine(known.id, engine_id);
            try launcher.library.setIncomplete(known.id, true);
        } else try launcher.library.add(.{ .game = launcher.game, .folder = folder, .made = if (prepared.made) prepared.origin else null, .engine = engine_id, .pinned = pinned, .incomplete = true });
        const id = launcher.installation().?.id;
        if (request.release) |release| try launcher.library.setRelease(id, release.name);
        try launcher.library.setDiscs(id, request.sources);
        try launcher.library.setInstallOptions(id, &launcher.discs.options);
        try launcher.settings.save(launcher.io);
        return id;
    }

    /// Puts the list back as it was before `markIncomplete` failed. What can't be is lost with the
    /// settings, which can't be saved either.
    fn unmark(launcher: *Launcher, shown: ?library.Installation, there: ?library.Installation) void {
        if (there) |known| {
            launcher.library.setIncomplete(known.id, known.incomplete) catch {};
            if (known.pinned) |version| launcher.library.pin(known.id, version) catch {} else launcher.library.setEngine(known.id, known.engine) catch {};
        } else if (launcher.installation()) |added| {
            if (added.incomplete and (shown == null or !std.mem.eql(u8, shown.?.id, added.id))) launcher.library.remove(added.id) catch {};
        }
        if (shown) |before| launcher.library.select(before.id) catch {};
    }

    /// Takes in what the install that runs did.
    fn followInstall(launcher: *Launcher, installing: *Installing) Allocator.Error!void {
        // Whatever fails, one that is over isn't followed again.
        defer if (installing.job.isOver()) {
            installing.over = true;
        };
        while (installing.job.next()) |event| {
            try installing.flow.take(event);
            switch (event) {
                .making => |folder| {
                    // The work waits for the answer, so its memory is free to use.
                    installing.noted = try launcher.noteMaking(installing.job.arena(), folder);
                    installing.job.answer(.noted);
                },
                .held => |folder| {
                    installing.left = true;
                    try launcher.report(.{ .files_held = folder });
                },
                .left => |folder| {
                    installing.left = true;
                    try launcher.report(.{ .copy_left = folder });
                },
                .missing => |media| launcher.library.setMissing(installing.id, media),
                .looked => |found| try launcher.library.setCondition(installing.id, found),
                .ended => |outcome| try launcher.tookInstall(installing, outcome),
                else => {},
            }
        }
        if (!installing.job.isOver()) return;
        // One that is left is tried again at the next start.
        if (installing.noted) |id| if (!installing.left) try launcher.forgetLeftover(id);
        installing.flow.stopped();
        switch (installing.flow.phase) {
            .done => {
                try launcher.note(strings.launcher_log.install_done, .{});
                // The box is ticked first: the player unticks it to take the shortcut away.
                if (!installing.completes) try launcher.setShortcut(true);
            },
            .canceled => try launcher.note(strings.launcher_log.install_canceled, .{}),
            // The problem was told.
            else => {},
        }
        // A game that is only added to isn't resumed.
        if (installing.completes) return;
        const whole = installing.flow.whole.items;
        if (installing.flow.phase == .done or whole.len == 0) return;
        // Only now, so that a computer that stops during the install leaves no such claim.
        launcher.library.setWhole(installing.id, whole, installing.engine) catch |err| return launcher.report(.{ .not_kept = err });
        try launcher.keep();
    }

    /// Makes the shortcut on the desktop that starts the launcher and the game, or takes away the one it
    /// made.
    pub fn setShortcut(launcher: *Launcher, on: bool) Allocator.Error!void {
        try launcher.shortcut.set(launcher.gpa, launcher.io, launcher.game.name, on);
    }

    /// The install ended by itself. Only one that succeeded loses its mark.
    fn tookInstall(launcher: *Launcher, installing: *const Installing, outcome: installs.Outcome) Allocator.Error!void {
        if (outcome == .failed) {
            const failure = outcome.failed;
            try launcher.report(if (installing.completes) .{ .completion_failed = failure } else .{ .install_failed = failure });
            if (installing.flow.log) |path| launcher.notice.?.log = try launcher.notice_memory.allocator().dupe(u8, path);
            return;
        }
        if (installing.completes) return launcher.completion.reset();
        launcher.library.setIncomplete(installing.id, false) catch |err| return launcher.report(.{ .not_kept = err });
        // The next install starts from nothing.
        launcher.discs.reset();
        launcher.install_version = null;
        launcher.install_follows = false;
        launcher.destination = null;
        try launcher.shownChanged();
        try launcher.keep();
        // The player asked for it, and may not be on the install's screen.
        for (installing.flow.warnings.items) |warning| switch (warning) {
            .without_translation => |failure| try launcher.report(.{ .translation_refused = failure }),
            .without_medium => {},
        };
    }

    /// An installation was copied to `folder`, which the launcher made.
    fn tookCopy(launcher: *Launcher, copying: Copying, folder: []const u8, origin: ?disk.Origin) Allocator.Error!void {
        switch (copying.purpose) {
            .move => launcher.library.relocate(copying.id, folder, origin) catch |err| return launcher.report(.{ .not_kept = err }),
            .duplicate => {
                const original = launcher.library.find(copying.id) orelse return;
                launcher.library.add(.{
                    .game = original.game,
                    .name = original.name,
                    .folder = folder,
                    .release = original.release,
                    .made = origin,
                    .engine = original.engine,
                    .options = original.options,
                    .pinned = original.pinned,
                }) catch |err| return launcher.report(.{ .not_kept = err });
                launcher.library.setMissing(launcher.installation().?.id, original.missing);
            },
        }
        try launcher.shownChanged();
        try launcher.library.setCondition(launcher.installation().?.id, .writable);
        launcher.library.setOrigin(launcher.installation().?.id, origin);
        try launcher.keep();
    }

    fn tookEngine(launcher: *Launcher, path: []const u8, answer: engines.Answer) Allocator.Error!void {
        switch (answer) {
            .version => |version| try launcher.chose(.external, path, version),
            .too_old => |version| try launcher.report(.{ .engine_too_old = version }),
            .stranger => try launcher.report(.{ .not_engine = path }),
            .unstartable => |err| try launcher.report(.{ .engine_unstartable = .{ .program = path, .err = err } }),
        }
    }

    fn tookArchive(launcher: *Launcher, path: []const u8, outcome: stores.Outcome) Allocator.Error!void {
        switch (outcome) {
            .added => |added| try launcher.chose(.managed, added.program, added.version),
            .refused => |why| try launcher.report(.{ .archive_refused = .{ .file = std.fs.path.basename(path), .why = why, .needed = .host } }),
        }
    }

    /// Tells what came of comparing the archive at `path` with its release. The engine is used whatever
    /// it is: the player may have built it.
    fn tookOfficial(launcher: *Launcher, path: []const u8, official: Official) Allocator.Error!void {
        const file = std.fs.path.basename(path);
        switch (official.verdict) {
            .matches => try launcher.noteEngine(strings.launcher_log.official, official.version),
            .differs => try launcher.report(.{ .archive_unofficial = .{ .file = file, .version = official.version } }),
            .uncompared => |err| try launcher.report(.{ .archive_uncompared = .{ .file = file, .version = official.version, .err = err } }),
        }
    }

    /// Uses the engine that the player picked. The one on its way would take its place, so it stops.
    fn chose(launcher: *Launcher, kind: engines.Kind, program: []const u8, version: engines.Version) Allocator.Error!void {
        const shown = if (launcher.installation()) |installed| installed.id else null;
        const stays = if (launcher.pinnedVersion()) |pinned| kind == .managed and pinned.order(version) == .eq else false;
        // The version the installation stays on is back, and nothing else changes.
        if (stays) {
            _ = launcher.engines.add(launcher.game.engine, kind, program, version) catch |err| return launcher.report(.{ .not_kept = err });
        } else launcher.useEngine(kind, program, version, shown) catch |err| return launcher.report(.{ .not_kept = err });
        launcher.cancelDownload();
        launcher.beside = null;
        // A download may have failed meanwhile, which doesn't matter any more.
        launcher.notice = null;
        try launcher.keep();
    }

    /// Adds the engine at `path` to the list, and puts it in use for the installation `id`.
    /// The engine is another one, or was chosen again: the discs that it couldn't read are read again.
    fn retryDiscs(launcher: *Launcher) void {
        launcher.discs.retry();
        launcher.completion.discs.retry();
    }

    fn useEngine(launcher: *Launcher, kind: engines.Kind, path: []const u8, version: engines.Version, id: ?[]const u8) !void {
        try launcher.putInUse(try launcher.engines.add(launcher.game.engine, kind, path, version), id);
    }

    /// The installation `id`, or null when it stays on its version: what is for those that follow the
    /// version in use leaves it alone.
    fn unlessPinned(launcher: *const Launcher, id: ?[]const u8) ?[]const u8 {
        const installed = launcher.library.find(id orelse return null) orelse return id;
        return if (installed.pinned == null) id else null;
    }

    /// Makes `installed` the engine of the installation `id` and of new ones. A managed one becomes
    /// the version in use, which the installation follows from then on.
    fn putInUse(launcher: *Launcher, installed: engines.Installed, id: ?[]const u8) !void {
        launcher.managed_due = false;
        launcher.retryDiscs();
        try launcher.engines.choose(installed.id);
        if (installed.kind == .managed) try launcher.engines.use(installed.id);
        if (id) |given| try launcher.library.setEngine(given, switch (installed.kind) {
            .external => installed.id,
            .managed => null,
        });
    }

    /// Writes the settings. What can't be written still holds until the launcher closes.
    fn keep(launcher: *Launcher) Allocator.Error!void {
        launcher.settings.save(launcher.io) catch |err| try launcher.report(.{ .not_kept = err });
    }

    /// Shows a problem with one of the mods that are installed one after the other, under those of the
    /// others.
    fn reportAlso(launcher: *Launcher, problem: Problem) Allocator.Error!void {
        const notice = launcher.notice orelse return launcher.report(problem);
        const before = try launcher.gpa.dupe(u8, notice.text);
        defer launcher.gpa.free(before);
        try launcher.report(problem);
        launcher.notice.?.text = try std.mem.join(launcher.notice_memory.allocator(), "\n", &.{ before, launcher.notice.?.text });
    }

    /// Writes a line of `strings.launcher_log` in the log.
    pub fn note(launcher: *const Launcher, comptime text: []const u8, values: anytype) Allocator.Error!void {
        const log = launcher.log orelse return;
        var memory: std.heap.ArenaAllocator = .init(launcher.gpa);
        defer memory.deinit();
        log.add(try strings.fill(memory.allocator(), text, values));
    }

    /// Starts `job` with `work`. Without a thread for it, the player is told, the job is gone, and it
    /// returns false.
    fn started(launcher: *Launcher, job: anytype, comptime work: anytype, args: anytype) Allocator.Error!bool {
        job.start(work, args) catch |err| {
            try launcher.report(.{ .no_thread = err });
            job.destroy();
            return false;
        };
        return true;
    }

    /// Names the folder that a job is about to make in the settings, so that a launcher that is stopped
    /// deletes it at the next start. Returns its id there, or null when it can't be named.
    fn noteMaking(launcher: *Launcher, arena: Allocator, folder: []const u8) Allocator.Error!?[]const u8 {
        const id = leftovers.note(launcher.settings, arena, folder) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return null;
        };
        try launcher.keep();
        return id;
    }

    /// The same, of the engine in `version`, or in the latest there is.
    fn noteEngine(launcher: *const Launcher, comptime text: []const u8, version: ?engines.Version) Allocator.Error!void {
        var buffer: [128]u8 = undefined;
        const words = if (version) |given| std.fmt.bufPrint(&buffer, "{f}", .{given}) catch "" else strings.launcher_log.latest;
        try launcher.note(text, .{ .engine = launcher.game.engine.name, .version = words });
    }

    /// Shows a problem, in place of the last one.
    pub fn report(launcher: *Launcher, problem: Problem) Allocator.Error!void {
        launcher.notice = null;
        _ = launcher.notice_memory.reset(.retain_capacity);
        const arena = launcher.notice_memory.allocator();
        const unstartable = switch (problem) {
            .engine_unstartable, .game_unstartable => true,
            .archive_refused => |what| what.why == .unstartable,
            else => false,
        };
        const words = try problem.words(arena, launcher.game);
        const needed = if (unstartable) launcher.newerSystem() else null;
        launcher.notice = .{
            .kind = problem,
            .title = try problem.title(arena, launcher.game, if (launcher.engine()) |installed| installed.isUsable() else false),
            .text = if (needed) |name| try std.mem.concat(arena, u8, &.{ words, " ", try strings.fill(arena, strings.problems.newer_system, .{ .engine = launcher.game.engine.name, .system = name }) }) else words,
            .said = switch (problem) {
                .install_failed, .completion_failed, .translation_refused => |failure| if (failure.said) |said| try arena.dupe(u8, said) else null,
                else => null,
            },
            // The others that have one get it after this.
            .log = switch (problem) {
                .download_failed, .digest_wrong, .release_unready, .no_release, .release_gone, .release_too_old => if (launcher.log) |log| try arena.dupe(u8, log.path) else null,
                else => null,
            },
        };
        try launcher.note(strings.launcher_log.problem, .{
            .text = launcher.notice.?.text,
            .id = switch (problem) {
                // The words may be the same for several.
                .download_failed => |err| @errorName(err),
                else => @tagName(problem),
            },
        });
    }

    /// The player has read the last problem.
    pub fn dismiss(launcher: *Launcher) void {
        launcher.notice = null;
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

    /// Makes an archive of the stand-in engine named `name`, and returns its path.
    fn makeArchive(fixture: *Fixture, name: []const u8, given: stand_in_archive.EngineArchive) ![]const u8 {
        const file = try fixture.path(name);
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = try stand_in_archive.makeEngine(fixture.program.arena(), given) });
        return file;
    }

    /// Lets the frames pass until what was picked is looked at, whatever else goes on.
    fn waitChecked(fixture: *Fixture) !void {
        for (0..2000) |_| {
            try fixture.launcher.update();
            if (fixture.launcher.checking == null) return;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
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
        // A minute: unpacking and hashing an engine takes long on a busy machine.
        for (0..12_000) |_| {
            try fixture.launcher.update();
            const launcher = &fixture.launcher;
            const reading = if (launcher.mods()) |list| list.isBusy() else false;
            if (launcher.canPick() and !launcher.discs.isLooking() and !launcher.completion.discs.isLooking() and launcher.surveying == null and launcher.getting == null and launcher.looking == null and launcher.own.looking == null and !launcher.look_due and launcher.starting == null and launcher.cleaning.items.len == 0 and !launcher.tidy_due and !reading and !launcher.catalogue.isReading()) return;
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

    /// Closes the launcher and starts it again on `network`, as the program does.
    fn restartOn(fixture: *Fixture, network: *StandInNetwork) !void {
        fixture.close();
        try fixture.open();
        fixture.launcher.network = network.network();
        try fixture.launcher.begin();
        try fixture.settle();
    }

    /// Closes the launcher and starts it again on `network`, without a wait before a game that starts
    /// right away.
    fn restartQuickly(fixture: *Fixture, network: *StandInNetwork) !void {
        fixture.close();
        try fixture.open();
        fixture.launcher.network = network.network();
        fixture.launcher.start_delay = .zero;
        try fixture.launcher.begin();
    }

    /// Puts out each of `versions`, and has the launcher update to it. The first one is downloaded
    /// for want of any engine.
    fn updateThrough(fixture: *Fixture, network: *StandInNetwork, versions: []const []const u8) !void {
        for (versions) |version| {
            _ = try network.publish(.{ .version = version });
            try fixture.restartOn(network);
            try fixture.launcher.updateEngine();
            try fixture.settle();
            try testing.expectEqual(null, fixture.launcher.notice);
            try fixture.expectEngine(version);
        }
    }

    fn expectEngine(fixture: *Fixture, version: []const u8) !void {
        try testing.expectFmt(version, "{f}", .{(fixture.launcher.engine() orelse return error.TestExpectedEngine).version});
    }

    fn expectOffer(fixture: *Fixture, version: []const u8, kind: updates.Offer.Kind) !void {
        const found = fixture.launcher.offer() orelse return error.TestExpectedOffer;
        try testing.expectFmt(version, "{f}", .{found.release.version});
        try testing.expectEqual(kind, found.kind);
    }

    /// The versions in the list of engines and in the store, which are the same, whatever their order.
    fn expectManaged(fixture: *Fixture, versions: []const []const u8) !void {
        try testing.expectEqual(versions.len, fixture.launcher.engines.items.items.len);
        for (versions) |version| {
            const file = try std.fmt.allocPrint(fixture.program.arena(), "data/engines/stand-in-engine/{s}", .{version});
            try fixture.program.tmp.dir.access(testing.io, file, .{});
            _ = try fixture.idOf(version);
        }
        var shelf = try fixture.program.tmp.dir.openDir(testing.io, "data/engines/stand-in-engine", .{ .iterate = true });
        defer shelf.close(testing.io);
        var entries = shelf.iterate();
        var count: usize = 0;
        while (try entries.next(testing.io)) |_| count += 1;
        try testing.expectEqual(versions.len, count);
    }

    fn idOf(fixture: *Fixture, version: []const u8) ![]const u8 {
        for (fixture.launcher.engines.items.items) |installed| {
            if (installed.version.order(try .parse(version)) == .eq) return installed.id;
        }
        return error.TestExpectedEngine;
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
    try testing.expect(launcher.installation().?.made == null);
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

    // It is there at the next start, which only looks for a newer one.
    try fixture.restart();
    launcher.network = network.network();
    const asked = network.askedOf(&stand_in.engine);
    try launcher.begin();
    try testing.expectEqual(null, launcher.getting);
    // The player can play meanwhile.
    try testing.expect(launcher.canPlay());
    try fixture.settle();
    try testing.expectEqual(asked + 1, network.askedOf(&stand_in.engine));
    try testing.expectEqual(null, launcher.offer());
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

test "a disc that the engine's tool couldn't read is read again once the engine is chosen again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    const beside = std.fs.path.dirname(fixture.program.path).?;
    const broken = try std.fs.path.join(fixture.program.arena(), &.{ beside, stand_in.broken_tool });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = broken, .data = "" });
    try files.writeFile(testing.io, .{ .sub_path = "disc.img", .data = "disc 1" });
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try launcher.pickDisc(0, try fixture.path("disc.img"));
    try fixture.settle();
    try testing.expect(launcher.discs.status(0).found.nothing == .no_tool);
    try Io.Dir.cwd().deleteFile(testing.io, broken);
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try testing.expectEqual(0, launcher.discs.status(0).found.medium.medium);
}

test "a disc waits for the engine, and an installed game given for one is added" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "disc.img", .data = "disc 1" });
    try launcher.pickDisc(0, try fixture.path("disc.img"));
    try fixture.settle();
    try testing.expect(launcher.discs.status(0).found.nothing == .no_engine);
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try testing.expectEqual(0, launcher.discs.status(0).found.medium.medium);

    const folder = try fixture.makeGame("game");
    try launcher.pickDisc(1, folder);
    try fixture.settle();
    try testing.expectEqual(null, launcher.installation());
    try launcher.addFromDisc(1);
    try fixture.settle();
    try testing.expectEqualStrings(folder, launcher.installation().?.folder);
    try testing.expect(launcher.discs.status(1) == .empty);
    try testing.expect(launcher.discs.status(0) == .found);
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

test "a newer engine is offered, and installed only when the player asks" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{"1.1.0"});
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();

    _ = try network.publish(.{ .version = "1.2.0", .notes = "New things" });
    const asked = network.askedOf(&stand_in.engine);
    try fixture.restartOn(&network);
    try fixture.expectOffer("1.2.0", .update);
    try testing.expectEqualStrings("New things", launcher.offer().?.release.notes);
    try fixture.expectEngine("1.1.0");
    try testing.expect(launcher.canPlay());
    try testing.expectEqual(asked + 1, network.askedOf(&stand_in.engine));
    // It isn't asked again, even when the player wants to.
    try testing.expect(!launcher.canLook());

    try launcher.updateEngine();
    try testing.expect(launcher.getting != null);
    try testing.expect(!launcher.canPlay());
    try fixture.settle();
    try testing.expectEqual(asked + 3, network.askedOf(&stand_in.engine));
    try testing.expectEqual(null, launcher.offer());
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0" });
    // Every installation follows it.
    for (launcher.library.items.items) |installed| try testing.expectFmt("1.2.0", "{f}", .{launcher.engineOf(installed).?.version});
    try fixture.restartOn(&network);
    try fixture.expectEngine("1.2.0");
    try testing.expect(launcher.canPlay());
}

test "the version in use and the ones before it are kept, as many as the player wants" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0", "1.3.0" });
    try fixture.expectManaged(&.{ "1.2.0", "1.3.0" });
    try fixture.launcher.settings.file.set("Launcher", Preferences.key.older_versions, "2");
    try fixture.launcher.settings.save(testing.io);
    try fixture.updateThrough(&network, &.{"1.4.0"});
    try fixture.expectManaged(&.{ "1.2.0", "1.3.0", "1.4.0" });
}

test "the player goes back, and stays there until they ask for another version" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try testing.expectFmt("1.1.0", "{f}", .{launcher.versionBefore().?.version});
    try launcher.goBack();
    try fixture.expectEngine("1.1.0");
    try testing.expectEqual(null, launcher.versionBefore());
    // Even a player who has updates installed for them.
    try launcher.settings.file.set("Launcher", Preferences.key.automatic_updates, "yes");
    try launcher.settings.save(testing.io);
    try fixture.restartOn(&network);
    try fixture.expectEngine("1.1.0");
    try fixture.expectOffer("1.2.0", .left);

    // It is still there, so nothing is downloaded.
    const asked = network.askedOf(&stand_in.engine);
    try launcher.updateEngine();
    try fixture.expectEngine("1.2.0");
    try testing.expectEqual(asked, network.askedOf(&stand_in.engine));
    try testing.expectEqual(null, launcher.offer());

    // One that is newer than what they left is offered as new, and no more.
    try launcher.goBack();
    _ = try network.publish(.{ .version = "1.3.0" });
    try fixture.restartOn(&network);
    try fixture.expectEngine("1.1.0");
    try fixture.expectOffer("1.3.0", .update);
    try launcher.updateEngine();
    try fixture.settle();
    try fixture.expectEngine("1.3.0");
    // The one before is the one they played with.
    try testing.expectFmt("1.1.0", "{f}", .{launcher.versionBefore().?.version});
    try fixture.expectManaged(&.{ "1.1.0", "1.3.0" });
}

test "updates are installed without a click only for the player who wants that" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{"1.1.0"});
    try launcher.settings.file.set("Launcher", Preferences.key.automatic_updates, "yes");
    try launcher.settings.save(testing.io);
    const files = try network.publish(.{ .version = "1.2.0" });
    const archive = network.answers.get(files.archive).?;
    try network.put(files.archive, .{ .fails = error.Interrupted });
    // One that fails isn't tried again and again.
    try fixture.restartOn(&network);
    try fixture.expectNotice(.download_failed);
    try fixture.expectEngine("1.1.0");
    try fixture.expectOffer("1.2.0", .update);
    try network.put(files.archive, archive);
    try fixture.restartOn(&network);
    try fixture.expectEngine("1.2.0");
}

test "the launcher asks nothing of the network when the player doesn't let it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.settings.file.set("Launcher", Preferences.key.check_updates, "no");
    try launcher.settings.save(testing.io);
    _ = try network.publish(.{});
    try fixture.restartOn(&network);
    try testing.expectEqual(null, launcher.engine());
    try testing.expectEqual(0, network.askedOf(&stand_in.engine));
    try launcher.download();
    try fixture.settle();
    try fixture.expectEngine("1.1.0");
    _ = try network.publish(.{ .version = "1.2.0" });
    const asked = network.askedOf(&stand_in.engine);
    try fixture.restartOn(&network);
    try testing.expectEqual(asked, network.askedOf(&stand_in.engine));
    try testing.expectEqual(null, launcher.offer());
    // They can still ask themselves.
    try launcher.lookForUpdates();
    try fixture.settle();
    try fixture.expectOffer("1.2.0", .update);
}

test "a whole start without the network: nothing is asked until the player asks" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{ .version = "1.2.0" });
    try network.put(own_update.test_address, .{ .bytes = own_update.testAnswer("9.0.0") });
    const launcher = &fixture.launcher;
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    // The others may not reach the network by themselves either.
    try launcher.setPreference(.automatic_updates, .{ .toggle = true });
    try launcher.setPreference(.prereleases, .{ .toggle = true });
    try launcher.setPreference(.start_game, .{ .toggle = true });
    // The first start, with nothing on this computer.
    try fixture.restartOn(&network);
    try testing.expectEqual(null, launcher.engine());
    // Nor does changing one while the launcher is open.
    try launcher.setPreference(.prereleases, .{ .toggle = false });
    try fixture.settle();
    // With a game and its engine, up to the end of the game that it starts by itself.
    try fixture.pickBoth("game");
    launcher.network = network.network();
    try fixture.restartQuickly(&network);
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
    try fixture.settle();
    try testing.expectEqual(0, network.asked.items.len);
    try testing.expectEqual(null, launcher.own.newer("0.1.0"));

    // Each only when the player asks for it.
    try launcher.lookForLauncher();
    try fixture.settle();
    try testing.expectEqual(1, network.asked.items.len);
    try testing.expectFmt("9.0.0", "{f}", .{launcher.own.newer("0.1.0").?.version});
    try launcher.lookForUpdates();
    try fixture.settle();
    try testing.expectEqual(2, network.asked.items.len);
}

test "without the network, the engine of a game that comes with one is downloaded only when the player asks" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{ .version = "1.2.0" });
    const launcher = &fixture.launcher;
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try launcher.setPreference(.automatic_updates, .{ .toggle = true });
    launcher.network = network.network();
    const folder = try fixture.makeGame("game");
    try launcher.pickFolder(folder);
    try fixture.settle();
    // The question alone asks for nothing, answered or not.
    try testing.expect(launcher.beside != null);
    try fixture.restartOn(&network);
    try testing.expectEqual(null, launcher.engine());
    try launcher.pickFolder(folder);
    try fixture.settle();
    try launcher.useBeside();
    try fixture.restartOn(&network);
    try testing.expect(launcher.canPlay());
    try testing.expectEqual(0, network.asked.items.len);

    // The download waits for what the player asked before it, then goes on by itself, once.
    try launcher.lookForUpdates();
    try launcher.manageEngine();
    try testing.expect(launcher.managed_due);
    try fixture.settle();
    try fixture.expectEngine("1.2.0");
    try testing.expect(!launcher.managed_due);
    // The release, its checksums and its archive.
    try testing.expectEqual(3, network.asked.items.len);
    try fixture.restartOn(&network);
    try testing.expectEqual(3, network.asked.items.len);
}

test "one switch is for the engine and the launcher, and holds at once" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{ .version = "1.2.0" });
    try network.put(own_update.test_address, .{ .bytes = own_update.testAnswer("9.0.0") });
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try fixture.restartOn(&network);
    try testing.expectEqual(0, network.asked.items.len);
    try launcher.setPreference(.check_updates, .{ .toggle = true });
    try fixture.settle();
    try testing.expectEqual(2, network.asked.items.len);
    try fixture.expectOffer("1.2.0", .external);
    try testing.expect(launcher.own.newer("0.1.0") != null);

    // Off, it stops what it was looking for.
    try network.put(own_update.test_address, .{ .stays = "{" });
    fixture.close();
    try fixture.open();
    launcher.network = network.network();
    try launcher.begin();
    try network.waiting.wait(testing.io);
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try fixture.settle();
    try testing.expect(!launcher.own.answered);
}

test "without checks no update is downloaded by itself, and one that is stops, not one the player asked for" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{"1.1.0"});
    const files = try network.publish(.{ .version = "1.2.0" });
    const archive = network.answers.get(files.archive).?;
    try fixture.restartOn(&network);
    try fixture.expectOffer("1.2.0", .update);
    // What an earlier check found isn't downloaded once the checks are off.
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try launcher.setPreference(.automatic_updates, .{ .toggle = true });
    try fixture.settle();
    try fixture.expectEngine("1.1.0");

    // On its way when the player turns them off.
    for ([_]bool{ false, true }) |asked| {
        try launcher.setPreference(.check_updates, .{ .toggle = true });
        try launcher.setPreference(.automatic_updates, .{ .toggle = !asked });
        try network.put(files.archive, .{ .stays = "x" });
        network.waiting.reset();
        fixture.close();
        try fixture.open();
        launcher.network = network.network();
        try launcher.begin();
        if (asked) {
            try fixture.settle();
            try launcher.updateEngine();
        }
        for (0..2000) |_| {
            try launcher.update();
            if (network.waiting.isSet()) break;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        try launcher.setPreference(.check_updates, .{ .toggle = false });
        try testing.expectEqual(!asked, launcher.getting.?.job.isCanceled());
        launcher.cancelDownload();
        try fixture.settle();
        try testing.expectEqual(null, launcher.notice);
        try fixture.expectEngine("1.1.0");
    }
    try network.put(files.archive, archive);
}

test "an update that is downloaded before the game starts by itself only delays it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{"1.1.0"});
    try fixture.pickBoth("game");
    try launcher.manageEngine();
    try fixture.settle();
    try launcher.setPreference(.automatic_updates, .{ .toggle = true });
    try launcher.setPreference(.start_game, .{ .toggle = true });
    _ = try network.publish(.{ .version = "1.2.0" });
    fixture.close();
    try fixture.open();
    launcher.network = network.network();
    launcher.start_delay = .fromMilliseconds(300);
    try launcher.begin();
    var updated = false;
    for (0..4000) |_| {
        try launcher.update();
        updated = updated or launcher.getting != null;
        if (launcher.starting == null or launcher.gameRuns()) break;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    try testing.expect(updated);
    try testing.expect(launcher.gameRuns());
    try fixture.expectEngine("1.2.0");
    _ = try fixture.waitTurn();
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
}

test "a system too old for the engine is told, and nothing is downloaded for it unasked" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{});
    const launcher = &fixture.launcher;
    for ([_]?u32{ 9, 10, null }) |system| {
        fixture.close();
        try fixture.open();
        launcher.network = network.network();
        launcher.system = system;
        const needed: ?[]const u8 = if (system == 9) "System 10" else null;
        try testing.expectEqualDeep(needed, launcher.newerSystem());
        try launcher.report(.{ .engine_unstartable = .{ .program = "engine", .err = error.InvalidExe } });
        try testing.expectEqual(needed != null, std.mem.endsWith(u8, launcher.notice.?.text, "Stand-in Engine needs System 10 or later."));
        launcher.dismiss();
        try launcher.begin();
        try fixture.settle();
        try testing.expectEqual(needed == null, launcher.engine() != null);
    }
}

test "the launcher's log tells what went on, and a download that fails has it to open" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    var log: Log = try .init(testing.allocator, testing.io, launcher.settings.folder.?);
    defer log.deinit();
    launcher.log = &log;
    launcher.network = network.network();
    const files = try network.publish(.{});
    const archive = network.answers.get(files.archive).?;
    try network.put(files.archive, .{ .fails = error.Interrupted });
    try launcher.download();
    try fixture.settle();
    try fixture.expectNotice(.download_failed);
    try testing.expectEqualStrings(log.path, launcher.notice.?.log.?);
    try network.put(files.archive, archive);
    try launcher.download();
    try fixture.settle();
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, log.path, fixture.program.arena(), .unlimited);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    for ([_][]const u8{ "Downloading Stand-in Engine (the latest).", "[Interrupted]", "Downloading Stand-in Engine 1.1.0.", "Stand-in Engine 1.1.0 is in the store." }) |expected| {
        try testing.expect(std.mem.endsWith(u8, lines.next().?, expected));
    }
    try testing.expectEqual(null, lines.next());
    launcher.log = null;
}

test "pre-releases are looked for as soon as the player wants them" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    _ = try network.publish(.{ .version = "1.2.0-rc.1", .prerelease = true });
    try fixture.restartOn(&network);
    try testing.expectEqual(null, launcher.offer());
    try launcher.setPreference(.prereleases, .{ .toggle = true });
    try fixture.settle();
    try fixture.expectOffer("1.2.0-rc.1", .external);
    try testing.expectEqual(null, launcher.notice);
}

test "the game starts right away once, and the player can stop it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try launcher.setPreference(.start_game, .{ .toggle = true });
    try fixture.program.reply("play", .{ .stderr = "error: Broken\n", .exit = 1 });
    try fixture.restartQuickly(&network);
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
    // It crashed: the launcher says so, and doesn't start it again.
    for (0..20) |_| {
        try fixture.settle();
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try testing.expectEqual(null, launcher.takeTurn());
    try fixture.expectNotice(.game_failed);

    // The next time, the player stops it before it starts, and turns it off.
    fixture.close();
    try fixture.open();
    launcher.start_delay = .fromSeconds(60);
    try launcher.begin();
    try testing.expectEqual(null, launcher.secondsToStart());
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.secondsToStart() != null) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    const left = launcher.secondsToStart().?;
    try testing.expect(left > 50 and left <= 60);
    launcher.cancelStart();
    try fixture.settle();
    try testing.expect(!launcher.gameRuns());
    try testing.expect(launcher.canPlay());
    try launcher.setPreference(.start_game, .{ .toggle = false });
    try fixture.restartQuickly(&network);
    try fixture.settle();
    try testing.expectEqual(null, launcher.takeTurn());
}

test "the game doesn't start right away when it runs already, or when something isn't in order" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.setPreference(.start_game, .{ .toggle = true });
    // Without an installation.
    try fixture.restartQuickly(&network);
    try testing.expectEqual(null, launcher.starting);
    try fixture.settle();
    try fixture.pickBoth("game");
    try fixture.program.hold();
    try launcher.play();
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    // Another launcher opens during the game, and stays when it ends.
    try fixture.restartQuickly(&network);
    try fixture.program.release();
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
    try fixture.settle();
    try testing.expectEqual(null, launcher.takeTurn());

    try fixture.program.tmp.dir.deleteFile(testing.io, "game/game.dat");
    try fixture.restartQuickly(&network);
    try fixture.settle();
    try fixture.expectState(.not_found);
    try testing.expectEqual(null, launcher.takeTurn());
    try testing.expect(!launcher.gameRuns());
}

test "the game doesn't start right away over a question about its engine, nor while an install waits for a disc" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    launcher.start_delay = .zero;
    try fixture.pickBoth("game");
    // A game with an engine of its own, which the one in use could play.
    const folder = try fixture.makeGame("second");
    const program = try std.fs.path.join(fixture.program.arena(), &.{ folder, std.fs.path.basename(fixture.program.path) });
    try Io.Dir.cwd().copyFile(fixture.program.path, Io.Dir.cwd(), program, testing.io, .{});
    const reply = try std.fs.path.join(fixture.program.arena(), &.{ folder, "version.stdout.txt" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = reply, .data = "engine 1.1.0\n" });
    try launcher.pickFolder(folder);
    try fixture.settle();
    try testing.expect(launcher.beside != null);
    try testing.expect(launcher.canPlay());
    launcher.starting = .{};
    try launcher.update();
    try testing.expectEqual(null, launcher.starting);
    try testing.expect(!launcher.gameRuns());
    try testing.expect(launcher.beside != null);
    try launcher.useBeside();

    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .ask = 1 } } };
    try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
    try launcher.install();
    try testing.expectEqual(1, try waitQuestion(fixture));
    launcher.starting = .{};
    try launcher.update();
    try testing.expectEqual(null, launcher.starting);
    try testing.expect(!launcher.gameRuns());
    try testing.expectEqual(1, launcher.awaited().?);
    try launcher.answerInstall(.without);
    try fixture.settle();
    try testing.expectEqual(null, launcher.takeTurn());
}

test "a look for updates delays nothing, and one that fails says nothing" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{"1.1.0"});
    const latest = "https://api.github.com/repos/stand-in/engine/releases/latest";
    _ = try network.publish(.{ .version = "1.2.0" });
    try fixture.restartOn(&network);

    // What GitHub said last still holds.
    try network.put(latest, .{ .fails = error.NoNetwork });
    try fixture.restartOn(&network);
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(error.NoNetwork, launcher.news.failed.?);
    try fixture.expectOffer("1.2.0", .update);
    try testing.expect(launcher.canLook());

    try network.put(latest, .{ .stays = "{" });
    fixture.close();
    try fixture.open();
    launcher.network = network.network();
    try launcher.begin();
    try network.waiting.wait(testing.io);
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.surveying == null) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try testing.expect(launcher.looking != null);
    try testing.expect(launcher.canPlay());
}

test "pre-releases are offered only to the player who wants them" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{"1.1.0"});
    _ = try network.publish(.{ .version = "1.2.0-rc.1", .prerelease = true });
    try fixture.restartOn(&network);
    try testing.expectEqual(null, launcher.offer());
    try launcher.settings.file.set("Launcher", Preferences.key.prereleases, "yes");
    // The answer was for the others, so GitHub can be asked again.
    try testing.expect(launcher.canLook());
    try launcher.lookForUpdates();
    try fixture.settle();
    try fixture.expectOffer("1.2.0-rc.1", .update);
    try launcher.settings.file.set("Launcher", Preferences.key.prereleases, "no");
    try testing.expectEqual(null, launcher.offer());
    try testing.expect(!launcher.canUpdate());
}

test "an engine used where it is is never updated nor deleted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    _ = try network.publish(.{ .version = "1.2.0" });
    try fixture.restartOn(&network);
    try fixture.expectOffer("1.2.0", .external);
    try testing.expect(!launcher.canUpdate());
    const asked = network.askedOf(&stand_in.engine);
    try launcher.updateEngine();
    try fixture.settle();
    try testing.expectEqual(asked, network.askedOf(&stand_in.engine));
    try testing.expectEqual(null, launcher.versionBefore());

    const id = launcher.engine().?.id;
    try launcher.removeEngine(id, false);
    try testing.expect(launcher.engine() != null);
    try launcher.removeEngine(id, true);
    try testing.expectEqual(null, launcher.engine());
    try testing.expectEqual(null, launcher.installation().?.engine);
    try fixture.program.tmp.dir.access(testing.io, std.fs.path.basename(fixture.program.path), .{});
}

test "the engine that comes with a game is offered, and used where it is" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    // As the engine's archive leaves it, with the game installed inside.
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    const found = launcher.beside.?;
    try testing.expectEqualStrings(fixture.program.path, found.program);
    try testing.expectFmt("1.1.0-rc.9", "{f}", .{found.answer.version});
    // Nothing is used until the player says so.
    try testing.expectEqual(null, launcher.engine());
    try launcher.useBeside();
    try testing.expectEqual(null, launcher.beside);
    try testing.expect(launcher.canPlay());
    const engine = launcher.engine().?;
    try testing.expectEqual(engines.Kind.external, engine.kind);
    try testing.expectEqualStrings(fixture.program.path, engine.program);
    try fixture.restart();
    try testing.expectEqualStrings(fixture.program.path, launcher.engine().?.program);

    // Another game beside it is played with it already, and one on the list has its engine.
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expectEqual(null, launcher.beside);
    try testing.expect(launcher.canPlay());
}

test "the launcher looks after the engine of a game that comes with one" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{ .version = "1.2.0" });
    const launcher = &fixture.launcher;
    launcher.network = network.network();
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try testing.expect(launcher.beside != null);
    try launcher.manageEngine();
    try testing.expectEqual(null, launcher.beside);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try fixture.expectEngine("1.2.0");
    try testing.expectEqual(engines.Kind.managed, launcher.engine().?.kind);
    // The one that is there is neither on the list nor touched.
    try fixture.expectManaged(&.{"1.2.0"});
    try fixture.program.tmp.dir.access(testing.io, std.fs.path.basename(fixture.program.path), .{});

    // The next one takes the version that is there, without a download.
    const asked = network.asked.items.len;
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expect(launcher.beside != null);
    try launcher.manageEngine();
    try fixture.settle();
    try testing.expectEqual(asked, network.asked.items.len);
    try fixture.expectEngine("1.2.0");

    // The player said so once: the folder picked again isn't asked about.
    try launcher.pickFolder(try fixture.path("game"));
    try fixture.settle();
    try testing.expectEqual(null, launcher.beside);
}

test "an engine that comes with a game and can't be used leaves the launcher's" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.program.reply("version", .{ .stdout = "engine 1.0.2\n" });
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try testing.expectFmt("1.0.2", "{f}", .{launcher.beside.?.answer.too_old});
    try launcher.useBeside();
    try testing.expect(launcher.beside != null);
    try testing.expectEqual(null, launcher.engine());

    // The player's own copy plays the next game, so there is nothing to ask.
    try fixture.program.reply("version", .{ .stdout = "engine 1.1.0\n" });
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try testing.expectEqual(null, launcher.beside);
    const folder = try fixture.makeGame("second");
    const own = try std.fs.path.join(fixture.program.arena(), &.{ folder, std.fs.path.basename(fixture.program.path) });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = own, .data = "made up" });
    try launcher.pickFolder(folder);
    try fixture.settle();
    try testing.expectEqual(null, launcher.beside);
    try testing.expect(launcher.canPlay());
}

test "an installation found again with its engine is asked about when it lost its own" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const folder = try fixture.makeGame("game");
    const program = try std.fs.path.join(fixture.program.arena(), &.{ folder, std.fs.path.basename(fixture.program.path) });
    try Io.Dir.cwd().copyFile(fixture.program.path, Io.Dir.cwd(), program, testing.io, .{});
    const reply = try std.fs.path.join(fixture.program.arena(), &.{ folder, "version.stdout.txt" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = reply, .data = "engine 1.1.0\n" });
    try launcher.pickFolder(folder);
    try fixture.settle();
    try launcher.useBeside();
    try fixture.expectEngine("1.1.0");

    const moved = try fixture.path("moved");
    try fixture.program.tmp.dir.rename("game", fixture.program.tmp.dir, "moved", testing.io);
    try fixture.restart();
    try launcher.locate(moved);
    try fixture.settle();
    try testing.expectEqualStrings(moved, std.fs.path.dirname(launcher.beside.?.program).?);
    try launcher.useBeside();
    try testing.expect(launcher.canPlay());
}

test "the player switches between their own copy and the version the launcher keeps" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const arena = fixture.program.arena();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{ .version = "1.2.0" });
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try testing.expectEqual(0, (try launcher.otherEngines(arena)).len);
    launcher.network = network.network();
    // None is kept yet, so it is downloaded.
    try launcher.manageEngine();
    try fixture.settle();
    try fixture.expectEngine("1.2.0");
    try testing.expectEqual(null, launcher.installation().?.engine);

    for ([_][]const u8{ "1.1.0-rc.9", "1.2.0" }) |version| {
        const others = try launcher.otherEngines(arena);
        try testing.expectEqual(1, others.len);
        try testing.expectFmt(version, "{f}", .{others[0].version});
        try launcher.useVersion(others[0].id);
        try testing.expectEqual(null, launcher.notice);
        try fixture.expectEngine(version);
    }
}

test "an engine asked for while GitHub is asked for a newer one is downloaded after" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{ .version = "1.2.0" });
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    launcher.network = network.network();
    try launcher.begin();
    try testing.expect(launcher.looking != null);
    try launcher.manageEngine();
    try fixture.settle();
    try fixture.expectEngine("1.2.0");
}

test "a version is removed with its files, after a confirmation when it is in use" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    const first = try fixture.idOf("1.1.0");
    const second = try fixture.idOf("1.2.0");
    try testing.expect(!launcher.isInUse(first));
    try testing.expect(launcher.isInUse(second));
    try testing.expectEqualStrings(first, launcher.heirOf(second).?.id);
    try launcher.removeEngine(second, false);
    try testing.expectEqual(null, launcher.removing);
    try launcher.removeEngine(second, true);
    try testing.expect(!launcher.canPlay());
    try fixture.settle();
    try fixture.expectManaged(&.{"1.1.0"});
    try fixture.expectEngine("1.1.0");
    try testing.expect(launcher.canPlay());
    try testing.expectEqual(null, launcher.heirOf(first));
    try launcher.removeEngine(first, true);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try fixture.expectState(.no_engine);
    try testing.expect(launcher.canDownload());
}

test "a version whose folder holds a game is neither removed nor tidied away after an update" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    // One the list knows, and one it doesn't.
    const shelf = "data/engines/stand-in-engine/";
    try launcher.pickFolder(try fixture.makeGame(shelf ++ "1.1.0/game"));
    try fixture.settle();
    try dir.writeFile(testing.io, .{ .sub_path = shelf ++ "1.2.0/save", .data = "progress" });

    try launcher.removeEngine(try fixture.idOf("1.1.0"), true);
    try fixture.settle();
    try fixture.expectNotice(.version_holds);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, "game") != null);
    try launcher.removeEngine(try fixture.idOf("1.2.0"), true);
    try fixture.settle();
    try fixture.expectNotice(.version_holds);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, "save") != null);
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0" });

    // By default the launcher keeps one older version.
    try fixture.updateThrough(&network, &.{ "1.3.0", "1.4.0" });
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0", "1.3.0", "1.4.0" });
    for ([_][]const u8{ "1.1.0/game/game.dat", "1.2.0/save" }) |name|
        try dir.access(testing.io, try std.mem.concat(fixture.program.arena(), u8, &.{ shelf, name }), .{});
    // Once they are elsewhere, the versions go.
    try dir.deleteFile(testing.io, shelf ++ "1.2.0/save");
    try launcher.removeEngine(try fixture.idOf("1.2.0"), true);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try fixture.expectManaged(&.{ "1.1.0", "1.3.0", "1.4.0" });
}

test "a removal that is stopped leaves a version whole or gone, and never one to play with" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    // The launcher closes once the folder has left the store, before it could take that in.
    try launcher.removeEngine(try fixture.idOf("1.1.0"), true);
    for (0..2000) |_| {
        dir.access(testing.io, "data/engines/stand-in-engine/1.1.0", .{}) catch break;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    } else return error.TestTimedOut;
    try testing.expect(launcher.removing != null);
    try fixture.restart();
    try fixture.expectManaged(&.{"1.2.0"});
    try testing.expect(launcher.canPlay());

    // The launcher was killed: the folder is out of the store, with a part of it left, and the list wasn't
    // changed.
    fixture.close();
    try dir.createDirPath(testing.io, "data/downloads/engine-00000001-0");
    try dir.rename("data/engines/stand-in-engine/1.2.0", dir, "data/downloads/engine-00000001-0/removed", testing.io);
    try dir.deleteFile(testing.io, "data/downloads/engine-00000001-0/removed/tool.txt");
    try fixture.open();
    try fixture.settle();
    const id = try fixture.idOf("1.2.0");
    try testing.expect(!launcher.engines.find(id).?.isUsable());
    try testing.expect(!launcher.canPlay());
    try fixture.expectState(.no_engine);
    // The next one tidies up.
    try launcher.removeEngine(id, true);
    try fixture.settle();
    try testing.expectError(error.TestExpectedEngine, fixture.idOf("1.2.0"));
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "data/downloads/engine-00000001-0", .{}));
    launcher.network = network.network();
    try launcher.download();
    try fixture.settle();
    try fixture.expectEngine("1.2.0");
    try testing.expect(launcher.canPlay());
}

test "an engine whose files aren't in the store is taken off the list alone" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    // The settings were changed by hand.
    const other = try launcher.engines.add(&stand_in.engine, .managed, fixture.program.path, try .parse("1.1.0"));
    try launcher.removeEngine(other.id, true);
    try fixture.settle();
    try fixture.expectNotice(.version_elsewhere);
    try testing.expectEqual(0, launcher.engines.items.items.len);
    try fixture.program.tmp.dir.access(testing.io, std.fs.path.basename(fixture.program.path), .{});
}

test "no version is removed or replaced while the engine reads a disc" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    _ = try network.publish(.{ .version = "1.3.0" });
    try fixture.restartOn(&network);
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "disc.img", .data = "disc 1" });
    const disc = try fixture.path("disc.img");
    try launcher.pickDisc(0, disc);
    try testing.expect(launcher.discs.isLooking());
    try testing.expect(!launcher.canUpdate());
    const old = try fixture.idOf("1.1.0");
    try launcher.removeEngine(old, false);
    try testing.expectEqual(null, launcher.removing);

    // One that is started during an update holds back only the end of it.
    try fixture.settle();
    try launcher.updateEngine();
    for (0..2000) |_| {
        // Given again at each frame, so that it is always being read.
        try launcher.pickDisc(0, disc);
        try launcher.update();
        if (launcher.getting == null) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try testing.expect(launcher.tidy_due or launcher.removing != null);
    try fixture.settle();
    try fixture.expectManaged(&.{ "1.2.0", "1.3.0" });

    // One given while a version is removed is read after that.
    try launcher.removeEngine(try fixture.idOf("1.3.0"), true);
    try testing.expect(launcher.removing != null);
    try launcher.pickDisc(0, disc);
    try fixture.settle();
    try testing.expectEqual(0, launcher.discs.status(0).found.medium.medium);
    try fixture.expectManaged(&.{"1.2.0"});
}

test "an older version added from an archive is a way back" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try launcher.pickEngine(try fixture.makeArchive("old.zip", .{ .version = "1.1.0" }));
    try fixture.settle();
    try fixture.expectEngine("1.1.0");
    try launcher.settings.file.set("Launcher", Preferences.key.automatic_updates, "yes");
    try launcher.settings.save(testing.io);
    try fixture.restartOn(&network);
    try fixture.expectEngine("1.1.0");
    try fixture.expectOffer("1.2.0", .left);
}

test "no version changes while the game runs" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    _ = try network.publish(.{ .version = "1.3.0" });
    try fixture.restartOn(&network);
    try fixture.expectOffer("1.3.0", .update);
    // The engine in the store plays for the launcher.
    const folder = std.fs.path.dirname(launcher.engine().?.program).?;
    const hold = try std.fs.path.join(fixture.program.arena(), &.{ folder, "hold" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = hold, .data = "" });
    try launcher.play();
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    const asked = network.askedOf(&stand_in.engine);
    try testing.expect(!launcher.canUpdate());
    try launcher.updateEngine();
    try launcher.goBack();
    try launcher.removeEngine(try fixture.idOf("1.1.0"), true);
    try testing.expectEqual(null, launcher.getting);
    try testing.expectEqual(null, launcher.removing);
    try testing.expectEqual(asked, network.askedOf(&stand_in.engine));
    try fixture.expectEngine("1.2.0");
    try Io.Dir.cwd().deleteFile(testing.io, hold);
    try fixture.settle();
    try testing.expect(launcher.canUpdate());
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

test "an archive the player has is added to the engines, and Play uses it" {
    for (std.enums.values(archives.Kind)) |kind| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        const launcher = &fixture.launcher;
        try launcher.pickFolder(try fixture.makeGame("game"));
        try fixture.settle();
        // Whatever its name is.
        try launcher.pickEngine(try fixture.makeArchive("downloaded (1)", .{ .kind = kind }));
        try testing.expect(!launcher.canPlay());
        try fixture.settle();
        try testing.expectEqual(null, launcher.notice);
        const engine = launcher.engine().?;
        try testing.expectEqual(engines.Kind.managed, engine.kind);
        try testing.expectFmt("1.1.0", "{f}", .{engine.version});
        try testing.expect(std.mem.find(u8, engine.program, "stand-in-engine") != null);
        // The archive isn't needed any more.
        try fixture.program.tmp.dir.deleteFile(testing.io, "downloaded (1)");
        try fixture.restart();
        try testing.expect(launcher.canPlay());
    }
}

test "an archive the player has is compared with the official one of its version, and used whatever it is" {
    const Case = struct { release: ?StandInNetwork.Release, words: ?[]const u8 };
    for ([_]Case{
        .{ .release = .{}, .words = null },
        .{ .release = .{ .wrong_digest = true }, .words = "downloaded (1) isn't the official archive of Stand-in Engine 1.1.0: it is damaged, or was changed. Download it again, unless you built it yourself." },
        .{ .release = .{ .has_checksums = false }, .words = "downloaded (1) couldn't be compared with the official archive of Stand-in Engine 1.1.0: its release has no checksum for it." },
        .{ .release = .{ .has_archive = false }, .words = "downloaded (1) couldn't be compared with the official archive of Stand-in Engine 1.1.0: its release has no checksum for it." },
        .{ .release = null, .words = "downloaded (1) couldn't be compared with the official archive of Stand-in Engine 1.1.0: its release has no checksum for it." },
    }) |case| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        var network: StandInNetwork = .init();
        defer network.deinit();
        const launcher = &fixture.launcher;
        var log: Log = try .init(testing.allocator, testing.io, launcher.settings.folder.?);
        defer log.deinit();
        launcher.log = &log;
        defer launcher.log = null;
        if (case.release) |release| _ = try network.publish(release);
        launcher.network = network.network();
        // Whatever its name is: it is compared by the name of the official archive.
        try launcher.pickEngine(try fixture.makeArchive("downloaded (1)", .{}));
        try fixture.settle();
        if (case.words) |words| {
            try testing.expectEqualStrings(words, launcher.notice.?.text);
            try testing.expectEqual(null, launcher.notice.?.title);
        } else try testing.expectEqual(null, launcher.notice);
        try testing.expectEqual(engines.Kind.managed, launcher.engine().?.kind);
        try testing.expectFmt("1.1.0", "{f}", .{launcher.engine().?.version});
        const text = try Io.Dir.cwd().readFileAlloc(testing.io, log.path, fixture.program.arena(), .unlimited);
        try testing.expectEqual(case.words == null, std.mem.find(u8, text, "The archive of Stand-in Engine 1.1.0 matches the official one.") != null);
    }
}

test "an archive the player has isn't compared when the launcher can't go on the network by itself" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    _ = try network.publish(.{ .wrong_digest = true });
    launcher.network = network.network();
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try launcher.pickEngine(try fixture.makeArchive("given.zip", .{}));
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(0, network.askedOf(&stand_in.engine));
    try testing.expectFmt("1.1.0", "{f}", .{launcher.engine().?.version});
}

test "an archive the player has is used when the network fails, which says why it wasn't compared" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const files = try network.publish(.{});
    try network.put(files.checksums, .{ .fails = error.Interrupted });
    launcher.network = network.network();
    try launcher.pickEngine(try fixture.makeArchive("given.zip", .{}));
    try fixture.settle();
    try testing.expect(std.mem.startsWith(u8, launcher.notice.?.text, "given.zip couldn't be compared with the official archive of Stand-in Engine 1.1.0: "));
    try testing.expectFmt("1.1.0", "{f}", .{launcher.engine().?.version});
}

test "an archive that can't be used is refused with the reason, and what was there stays" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    const other: Target = .{ .os = Target.host.os, .arch = if (Target.host.arch == .x86_64) .aarch64 else .x86_64 };
    const arena = fixture.program.arena();
    const whole = try stand_in_archive.makeEngine(arena, .{});
    const file = try fixture.path("given.zip");
    for ([_]struct { []const u8, []const u8 }{
        .{ "notes", "given.zip isn't an archive of Stand-in Engine." },
        .{ try stand_in_archive.make(arena, .zip, &.{.{ .name = "mod/notes.txt" }}), "given.zip isn't an archive of Stand-in Engine." },
        .{ whole[0 .. whole.len - 30], "given.zip is damaged or incomplete. Download it again." },
        .{ try stand_in_archive.makeEngine(arena, .{ .target = other }), try std.fmt.allocPrint(arena, "given.zip is for {f}. This computer needs the one for {f}.", .{ other, Target.host }) },
        .{ try stand_in_archive.makeEngine(arena, .{ .version = "1.0.2" }), "Stand-in Engine 1.0.2 is too old for this launcher. Get version 1.1.0-rc.3 or later." },
    }) |case| {
        const bytes, const words = case;
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = bytes });
        try launcher.pickEngine(file);
        try fixture.settle();
        try testing.expectEqualStrings(words, launcher.notice.?.text);
    }
    try Io.Dir.cwd().deleteFile(testing.io, file);
    try launcher.pickEngine(file);
    try fixture.settle();
    try testing.expectEqualStrings("given.zip can't be added: it isn't there.", launcher.notice.?.text);
    try testing.expectEqualStrings(fixture.program.path, launcher.engine().?.program);
    for ([_][]const u8{ "data/engines", "data/downloads" }) |path| {
        try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, path, .{}));
    }
}

test "adding an archive stops when the player cancels it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    // Its program never answers.
    try launcher.pickEngine(try fixture.makeArchive("given.zip", .{ .holds = true }));
    const waited = for (0..2000) |_| {
        try launcher.update();
        if (launcher.checking.?.unpacking) break true;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else false;
    try testing.expect(waited);
    launcher.cancelCheck();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(null, launcher.engine());
    for ([_][]const u8{ "data/engines", "data/downloads" }) |path| {
        try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, path, .{}));
    }
}

test "an archive is added during a download, which stops only once it is" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const files = try network.publish(.{ .version = "1.2.0" });
    try network.put(files.archive, .{ .stays = "the first bytes" });
    const launcher = &fixture.launcher;
    launcher.network = network.network();
    try launcher.begin();
    try network.waiting.wait(testing.io);
    try launcher.pickEngine(try fixture.makeArchive("old.zip", .{ .version = "1.0.2" }));
    try fixture.waitChecked();
    try fixture.expectNotice(.archive_refused);
    try testing.expect(!launcher.getting.?.job.isCanceled());
    try launcher.pickEngine(try fixture.makeArchive("good.zip", .{}));
    try fixture.waitChecked();
    try fixture.settle();
    // Only 1.2.0 is out, so 1.1.0 can't be compared: it is used all the same.
    try fixture.expectNotice(.archive_uncompared);
    try testing.expectFmt("1.1.0", "{f}", .{launcher.engine().?.version});
}

test "discs wait for an archive that is added, and one being read goes on" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const folder = fixture.program.tmp.dir;
    try folder.writeFile(testing.io, .{ .sub_path = "one.img", .data = "disc 1" });
    try folder.writeFile(testing.io, .{ .sub_path = "two.img", .data = "disc 2" });
    // Without an engine, a disc is read once the archive brings one.
    try launcher.pickDisc(0, try fixture.path("one.img"));
    try fixture.settle();
    try testing.expect(launcher.discs.status(0).found.nothing == .no_engine);
    const archive = try fixture.makeArchive("given.zip", .{});
    try launcher.pickEngine(archive);
    try fixture.settle();
    try testing.expectEqual(0, launcher.discs.status(0).found.medium.medium);

    // The same engine takes the place of the one that reads a disc.
    try folder.writeFile(testing.io, .{ .sub_path = "slow.img", .data = stand_in.disc_waits });
    try launcher.pickDisc(0, try fixture.path("slow.img"));
    try launcher.pickEngine(archive);
    try fixture.waitChecked();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.discs.isLooking());
    try stand_in.replaceFile(folder, "slow.img", "disc 1");
    try fixture.settle();
    try testing.expectEqual(0, launcher.discs.status(0).found.medium.medium);

    // A disc given while an archive is added is read once that is over, even when it was cancelled.
    try launcher.pickEngine(try fixture.makeArchive("held.zip", .{ .holds = true }));
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.checking.?.unpacking) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    try launcher.pickDisc(1, try fixture.path("two.img"));
    for (0..2000) |_| {
        try launcher.update();
        if (!launcher.discs.isLooking()) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    try testing.expect(launcher.discs.status(1).found.nothing == .no_engine);
    launcher.cancelCheck();
    try fixture.settle();
    try testing.expectEqual(1, launcher.discs.status(1).found.medium.medium);
}

test "an archive doesn't wait for a download that can't be stopped, and neither does Play" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    var end: Io.Event = .unset;
    // Before the network goes away, even when a check fails.
    defer {
        end.set(testing.io);
        fixture.settle() catch {};
    }
    try network.put("https://api.github.com/repos/stand-in/engine/releases/latest", .{ .deaf = &end });
    const launcher = &fixture.launcher;
    launcher.network = network.network();
    try launcher.begin();
    try network.waiting.wait(testing.io);
    launcher.cancelDownload();
    try launcher.pickEngine(try fixture.makeArchive("given.zip", .{}));
    try fixture.waitChecked();
    try testing.expectFmt("1.1.0", "{f}", .{launcher.engine().?.version});
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.waitChecked();
    try testing.expect(launcher.getting != null);
    try testing.expect(launcher.canPlay());
    end.set(testing.io);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.canPlay());
}

test "closing doesn't wait for what only reads from a network that can't be stopped" {
    for ([_]bool{ false, true }) |compares| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        var network: StandInNetwork = .init();
        defer network.deinit();
        var end: Io.Event = .unset;
        defer {
            end.set(testing.io);
            fixture.settle() catch {};
        }
        const launcher = &fixture.launcher;
        launcher.network = network.network();
        if (compares) {
            // The archive is in the store, and its release's checksums don't come.
            const files = try network.publish(.{});
            try network.put(files.checksums, .{ .deaf = &end });
            try launcher.pickEngine(try fixture.makeArchive("given.zip", .{}));
        } else {
            try network.put("https://api.github.com/repos/stand-in/engine/releases/latest", .{ .deaf = &end });
            try launcher.begin();
        }
        try network.waiting.wait(testing.io);
        const started: Io.Timestamp = .now(testing.io, .awake);
        launcher.stop();
        try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 5);
        try testing.expect(!end.isSet());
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
    try testing.expect(installed.made != null);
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
    try launcher.setGame(.{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 64 } } });
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqualStrings("[Sound]\r\nMusic=64\r\n", try files.readFileAlloc(testing.io, "first/game.ini", fixture.program.arena(), .unlimited));

    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expectEqual(80, launcher.sheet().?.read(&stand_in.music).value.range);
    try launcher.setGame(.{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 0 } } });
    try testing.expectEqualStrings("[Sound]\r\nMusic=64\r\n", try files.readFileAlloc(testing.io, "first/game.ini", fixture.program.arena(), .unlimited));
    fixture.close();
    try fixture.open();
    try testing.expect(!launcher.canSetGame());
    try testing.expectEqual(0, launcher.sheet().?.read(&stand_in.music).value.range);
    try fixture.settle();
    try testing.expect(launcher.canSetGame());
    // Another one picked in the list.
    const second = launcher.installation().?.id;
    try launcher.select(launcher.library.items.items[0].id);
    try testing.expectEqual(64, launcher.sheet().?.read(&stand_in.music).value.range);
    try launcher.select(second);
    try testing.expectEqual(0, launcher.sheet().?.read(&stand_in.music).value.range);
    // Off the list, it leaves the other one shown, then none.
    try launcher.remove(launcher.installation().?.id);
    try testing.expectEqual(64, launcher.sheet().?.read(&stand_in.music).value.range);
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
    try fixture.launcher.setGame(.{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 1 } } });
    try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "game/game.ini", .{}));
}

test "the game's settings are read-only while it runs, and read again when it ends" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try launcher.setGame(.{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 64 } } });
    try fixture.program.hold();
    try launcher.play();
    // From the moment it is asked to start.
    try testing.expect(!launcher.canSetGame());
    try launcher.setGame(.{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 1 } } });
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
    try testing.expectEqual(5, launcher.sheet().?.read(&stand_in.loud).value.range);

    // And so does the one that started it, once it has looked at the engine again.
    try fixture.settle();
    try fixture.program.reply("play", .{});
    try launcher.play();
    try files.writeFile(testing.io, .{ .sub_path = "game/game.ini", .data = "[Sound]\r\nLoud=7\r\n" });
    try fixture.settle();
    try testing.expectEqual(7, launcher.sheet().?.read(&stand_in.loud).value.range);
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
    try launcher.decide(.without);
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

/// The installation "game" with the mods "one", "two" and "two.pak", which were read, and a file of
/// settings that has lines for them. "two.pak" was downloaded, and "two" and it saved something.
fn prepareMods(fixture: *Fixture) !void {
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    for ([_][]const u8{ "game/mods/one", "game/mods/two", "game/kept", "given/one" }) |name| try files.createDirPath(testing.io, name);
    const bytes = try hog.build(fixture.program.arena(), &.{.{ .name = "a.shp", .data = "a" }});
    for ([_][2][]const u8{
        .{ "game/mods/two.pak", bytes },   .{ "game/mods/two.pak.sum", "words" },
        .{ "game/kept/two.dat", "kept" },  .{ "game/kept/two.pak.dat", "kept" },
        .{ "given/two.pak", bytes },       .{ "given/three.pak", bytes },
        .{ "given/one/mod.ini", "[Mod]" }, .{ "game/game.ini", "[Mods]\r\none=1\r\ntwo=1\r\nTWO.pak=1\r\ntwo.pak=0\r\ngone=0\r\n[Sound]\r\nMusic=3\r\n[Downloaded]\r\ntwo.pak=there\r\nother.pak=there\r\n" },
    }) |file| try files.writeFile(testing.io, .{ .sub_path = file[0], .data = file[1] });
    try fixture.launcher.readMods();
    try fixture.settle();
}

fn expectSettings(fixture: *Fixture, expected: []const u8) !void {
    try testing.expectEqualStrings(expected, try fixture.program.tmp.dir.readFileAlloc(testing.io, "game/game.ini", fixture.program.arena(), .unlimited));
}

/// The mods shown, in their order, with a dash before those that are off.
fn expectMods(fixture: *Fixture, expected: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    for (fixture.launcher.mods().?.items) |item| if (item.mod != null) try out.print(fixture.program.arena(), "{s}{s} ", .{ if (item.isOn()) "" else "-", item.name });
    try testing.expectEqualStrings(expected, std.mem.trim(u8, out.items, " "));
}

/// Lets the frames pass until the player is asked whether a mod is replaced.
fn waitAsking(fixture: *Fixture) !void {
    for (0..2000) |_| {
        try fixture.launcher.update();
        if ((fixture.launcher.changing_mods orelse return error.TestExpectedQuestion).asking != null) return;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "what a job did before the launcher closed is kept, though the launcher hadn't seen it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try prepareMods(fixture);
    // A mod that is removed.
    try launcher.removeMod("two.pak", false);
    while (files.access(testing.io, "game/mods/two.pak", .{})) |_| try testing.io.sleep(.fromMilliseconds(1), .awake) else |_| {}
    try fixture.restart();
    try expectSettings(fixture, "[Mods]\r\none=1\r\ntwo=1\r\ngone=0\r\n[Sound]\r\nMusic=3\r\n[Downloaded]\r\nother.pak=there\r\n");

    // One that is downloaded.
    launcher.network = network.network();
    try putMods(fixture, &network, &.{.{ .id = "viper", .version = "1.0" }});
    try launcher.readMods();
    try launcher.openCatalogue();
    try fixture.settle();
    try launcher.getMod("viper");
    while (std.meta.isError(files.access(testing.io, "game/mods/viper.pak", .{}))) try testing.io.sleep(.fromMilliseconds(1), .awake);
    try fixture.restart();
    try expectSettings(fixture, "[Mods]\r\none=1\r\ntwo=1\r\ngone=0\r\n[Sound]\r\nMusic=3\r\n[Downloaded]\r\nother.pak=there\r\nviper.pak=official\r\n");

    // A copy that is whole.
    try launcher.duplicate(try fixture.path("copies"));
    while (launcher.copying.?.noted == null) try launcher.update();
    while (std.meta.isError(files.access(testing.io, "copies/game", .{}))) try testing.io.sleep(.fromMilliseconds(1), .awake);
    try fixture.restart();
    try testing.expectEqual(2, launcher.library.items.items.len);
    try testing.expectEqual(0, (try leftovers.all(launcher.settings, fixture.program.arena())).len);
}

test "a mod is added, and the changes that aren't applied stay" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try prepareMods(fixture);
    const before = try fixture.program.tmp.dir.readFileAlloc(testing.io, "game/game.ini", fixture.program.arena(), .unlimited);
    try launcher.mods().?.toggle("one");
    try launcher.mods().?.moveTo("two", "one");
    try expectMods(fixture, "two -one two.pak");

    try launcher.addMod(&.{try fixture.path("given/three.pak")});
    try testing.expect(!launcher.canPlay() and !launcher.canPick() and !launcher.canChangeMods());
    try testing.expectEqual(.mod, launcher.unfinished().?);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try expectMods(fixture, "two -one two.pak three.pak");
    try testing.expectEqualStrings("three.pak", launcher.mods().?.chosen.?);
    try testing.expect(launcher.mods().?.hasChanges());
    try testing.expect(launcher.canApply(launcher.mods().?));
    // A new mod needs no line.
    try expectSettings(fixture, before);

    // One that is there waits for the answer, and closing asks about it.
    try launcher.addMod(&.{ try fixture.path("given/two.pak.sum"), try fixture.path("given/two.pak") });
    try waitAsking(fixture);
    try testing.expectEqualStrings("two.pak", launcher.changing_mods.?.asking.?);
    launcher.answerMod(false);
    try fixture.settle();
    try fixture.program.tmp.dir.access(testing.io, "game/mods/two.pak.sum", .{});
    try expectSettings(fixture, before);
    try launcher.addMod(&.{try fixture.path("given/two.pak")});
    try waitAsking(fixture);
    launcher.answerMod(true);
    try fixture.settle();
    // It wasn't downloaded, and its line in the order stays.
    try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "game/mods/two.pak.sum", .{}));
    try expectSettings(fixture, "[Mods]\r\none=1\r\ntwo=1\r\nTWO.pak=1\r\ntwo.pak=0\r\ngone=0\r\n[Sound]\r\nMusic=3\r\n[Downloaded]\r\nother.pak=there\r\n");
    try expectMods(fixture, "two -one two.pak three.pak");
    try testing.expectEqual(.loads, std.meta.activeTag(launcher.mods().?.statuses[2]));
    try testing.expect(launcher.mods().?.hasChanges());
}

test "what isn't one mod is refused with the reason" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try prepareMods(fixture);
    try launcher.addMod(&.{ try fixture.path("given/one"), try fixture.path("given/three.pak") });
    try testing.expectEqual(null, launcher.changing_mods);
    try fixture.expectNotice(.one_mod_at_a_time);
    try launcher.addMod(&.{try fixture.path("given")});
    try fixture.settle();
    try fixture.expectNotice(.mod_refused);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, "several mods: ") != null);
    // Not when the game's settings can't be written: what was downloaded can't be forgotten.
    const files = fixture.program.tmp.dir;
    try files.deleteFile(testing.io, "game/game.ini");
    try files.createDir(testing.io, "game/game.ini", .default_dir);
    try launcher.addMod(&.{try fixture.path("given/two.pak")});
    try waitAsking(fixture);
    launcher.answerMod(true);
    try fixture.settle();
    try fixture.expectNotice(.game_settings_not_kept);
    try files.access(testing.io, "game/mods/two.pak.sum", .{});
}

test "a mod changes only when nothing else works on the game, and the other way round" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    defer stand_in.script = .{};
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try prepareMods(fixture);
    const id = try fixture.program.arena().dupe(u8, launcher.installation().?.id);
    const settings = try files.readFileAlloc(testing.io, "game/game.ini", fixture.program.arena(), .unlimited);

    // A mod waits for the player's answer.
    try launcher.addMod(&.{try fixture.path("given/two.pak")});
    try waitAsking(fixture);
    try testing.expect(!launcher.canPick() and !launcher.canPlay() and !try launcher.canInstall() and !launcher.canChangeEngines() and !launcher.canResume(id));
    try launcher.duplicate(fixture.program.folder);
    try launcher.delete(id);
    try launcher.startListing(&stand_in.game.listings[0]);
    try launcher.play();
    try testing.expect(launcher.copying == null and launcher.deleting == null and launcher.listing == null and launcher.playing == null);
    launcher.answerMod(false);
    try fixture.settle();

    // A copy runs.
    try launcher.duplicate(fixture.program.folder);
    try expectNoModChange(fixture);
    try fixture.settle();
    // The copy has the mods, and is the one shown now.
    try launcher.select(id);
    try fixture.settle();

    // An install into another folder runs, and then is cancelled.
    stand_in.script = .{ .acts = &.{ .make_game, .{ .say = "  game.dat" }, .stay } };
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    try waitInstall(fixture);
    try expectNoModChange(fixture);
    launcher.cancelInstall();
    try fixture.settle();
    // What an install left isn't a game to add mods to.
    try testing.expect(launcher.installation().?.incomplete);
    try expectNoModChange(fixture);
    try launcher.resumeInstall(launcher.installation().?.id, false);
    try expectNoModChange(fixture);
    try fixture.settle();
    try testing.expectEqualStrings(settings, try files.readFileAlloc(testing.io, "game/game.ini", fixture.program.arena(), .unlimited));
}

test "taking an installation off the list asks about the changes to its mods first" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try files.createDirPath(testing.io, "game/mods/one");
    try launcher.readMods();
    try fixture.settle();
    try launcher.mods().?.toggle("one");
    try testing.expect(launcher.mods().?.hasChanges());
    try launcher.remove(launcher.installation().?.id);
    try testing.expectEqual(.remove, launcher.question.?);
    try launcher.decide(.back);
    try testing.expect(launcher.installation() != null);
    try testing.expect(launcher.mods().?.hasChanges());
    try launcher.remove(launcher.installation().?.id);
    try launcher.decide(.without);
    try testing.expectEqual(null, launcher.installation());
}

/// Nothing comes of adding a mod or removing one now.
fn expectNoModChange(fixture: *Fixture) !void {
    const launcher = &fixture.launcher;
    try testing.expect(!launcher.canChangeMods());
    try launcher.addMod(&.{try fixture.path("given/three.pak")});
    try launcher.removeMod("two", true);
    try testing.expectEqual(null, launcher.changing_mods);
}

test "a mod is removed with its lines, and the changes to the others stay" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try prepareMods(fixture);
    try launcher.mods().?.toggle("one");
    try launcher.mods().?.toggle("two.pak");
    try launcher.removeMod("two.pak", false);
    try testing.expect(!launcher.canPick());
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try expectMods(fixture, "-one two");
    const left = "[Mods]\r\none=1\r\ntwo=1\r\ngone=0\r\n[Sound]\r\nMusic=3\r\n[Downloaded]\r\nother.pak=there\r\n";
    try expectSettings(fixture, left);
    for ([_][]const u8{ "game/mods/two", "game/kept/two.dat", "game/kept/two.pak.dat" }) |name| try files.access(testing.io, name, .{});
    for ([_][]const u8{ "game/mods/two.pak", "game/mods/two.pak.sum" }) |name| try testing.expectError(error.FileNotFound, files.access(testing.io, name, .{}));
    // The change to the mod that went is no change any more.
    try launcher.mods().?.toggle("one");
    try testing.expect(!launcher.mods().?.hasChanges());
    try launcher.mods().?.toggle("one");
    try launcher.applyMods();
    try expectSettings(fixture, "[Mods]\r\none=0\r\ntwo=1\r\ngone=0\r\n[Sound]\r\nMusic=3\r\n[Downloaded]\r\nother.pak=there\r\n");

    try launcher.removeMod("two", true);
    try fixture.settle();
    try expectMods(fixture, "-one");
    try testing.expectError(error.FileNotFound, files.access(testing.io, "game/kept/two.dat", .{}));
    try files.access(testing.io, "game/kept/two.pak.dat", .{});
    try launcher.removeMod("two", true);
    try fixture.settle();
    try fixture.expectNotice(.mod_not_removed);
}

test "no mod is added or removed while the game runs, nor is one left by a launcher that closes" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try prepareMods(fixture);
    try fixture.program.hold();
    try launcher.play();
    _ = try fixture.waitTurn();
    try testing.expect(!launcher.canChangeMods());
    try launcher.addMod(&.{try fixture.path("given/three.pak")});
    try launcher.removeMod("two", true);
    try testing.expectEqual(null, launcher.changing_mods);
    try fixture.program.release();
    try fixture.settle();
    try files.access(testing.io, "game/mods/two", .{});

    // Closed while it asks.
    try launcher.addMod(&.{try fixture.path("given/two.pak")});
    try waitAsking(fixture);
    try fixture.restart();
    try launcher.readMods();
    try fixture.settle();
    try testing.expectError(error.FileNotFound, files.access(testing.io, "game/mods/.launcher", .{}));
    try files.access(testing.io, "game/mods/two.pak.sum", .{});
}

test "a change of the game's settings that isn't saved is told" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    // A folder takes the file's place after the file was read.
    try files.createDir(testing.io, "game/game.ini", .default_dir);
    try launcher.setGame(.{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 64 } } });
    try fixture.expectNotice(.game_settings_not_kept);
    try testing.expect(!launcher.canSetGame());
    try files.deleteDir(testing.io, "game/game.ini");
    try launcher.readGameSettings();
    try launcher.setGame(.{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 64 } } });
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

test "an installation is duplicated, and the original stays as it was" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    const dir = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try dir.writeFile(testing.io, .{ .sub_path = "game/save", .data = "progress" });
    const original = try arena.dupe(u8, launcher.installation().?.id);
    try launcher.rename(original, "Mine");
    try launcher.duplicate(fixture.program.folder);
    try testing.expect(!launcher.canPick());
    // The settings name the copy's folder before it is there.
    while (launcher.copying.?.noted == null) try launcher.update();
    try testing.expectEqualStrings(try fixture.path("game 2.partial"), launcher.settings.file.get("Copy copy-1", "Folder").?);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(null, launcher.settings.file.get("Copy copy-1", "Folder"));

    try fixture.restart();
    try testing.expectEqual(2, launcher.library.items.items.len);
    const shown = launcher.installation().?;
    try testing.expectEqualStrings(try fixture.path("game 2"), shown.folder);
    try testing.expectEqualStrings("Mine 2", shown.name);
    try testing.expect(shown.made != null);
    try testing.expect(launcher.canPlay());
    try dir.access(testing.io, "game 2/save", .{});
    const kept = launcher.library.find(original).?;
    try testing.expectEqualStrings(try fixture.path("game"), kept.folder);
    try testing.expect(kept.made == null);
    try testing.expectEqualStrings(kept.engine.?, shown.engine.?);
    try dir.access(testing.io, "game/save", .{});
}

test "a duplicate that is cancelled, or has no room, adds nothing" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    {
        const large = try dir.createFile(testing.io, "game/large", .{});
        defer large.close(testing.io);
        try large.setLength(testing.io, 1 << 30);
    }
    try launcher.duplicate(try fixture.path("copies"));
    while (if (launcher.copying.?.progress) |progress| progress.done == 0 else true) try launcher.update();
    launcher.cancelCopy();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(1, launcher.library.items.items.len);
    try testing.expectEqualStrings("", std.mem.trim(u8, launcher.settings.file.get("Copy copy-1", "Folder") orelse "", " "));
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "copies/game.partial", .{}));
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "copies/game", .{}));
}

test "what a copy left when the launcher was stopped is deleted at the next start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    const dir = fixture.program.tmp.dir;
    // One left halfway, one the player has put a file in, one that is gone, and one whose disk is away.
    try dir.createDirPath(testing.io, "one.partial/unfinished/copy/mods");
    try dir.writeFile(testing.io, .{ .sub_path = "one.partial/unfinished/copy/half", .data = "half" });
    try dir.createDirPath(testing.io, "two.partial/unfinished/copy");
    try dir.writeFile(testing.io, .{ .sub_path = "two.partial/note", .data = "mine" });
    // The launcher doesn't tidy up what it wasn't told of.
    try dir.createDirPath(testing.io, "other.partial/unfinished/copy");
    for ([_][]const u8{ "one.partial", "two.partial", "gone.partial", "away/three.partial" }) |folder|
        _ = try leftovers.note(launcher.settings, arena, try fixture.path(folder));
    try launcher.settings.save(testing.io);
    try fixture.restart();
    try launcher.begin();
    try fixture.settle();
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "one.partial", .{}));
    try dir.access(testing.io, "two.partial/note", .{});
    try dir.access(testing.io, "other.partial/unfinished/copy", .{});
    try fixture.expectNotice(.copy_left);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, try fixture.path("two.partial")) != null);
    const left = try leftovers.all(launcher.settings, arena);
    try testing.expectEqual(1, left.len);
    try testing.expectEqualStrings(try fixture.path("away/three.partial"), left[0].folder);
}

test "a launcher that stopped while it changed a game's files puts the game's own back at the next start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const dir = fixture.program.tmp.dir;
    const arena = fixture.program.arena();
    try fixture.pickBoth("game");
    // One of two files was replaced, and one was new.
    const stage = "game/launcher.partial/unfinished/";
    for ([_][]const u8{ stage ++ "text", stage ++ "before" }) |name| try dir.createDirPath(testing.io, name);
    for ([_][2][]const u8{
        .{ "game/words", "new" },         .{ stage ++ "before/words", "old" }, .{ "game/more", "new" },
        .{ stage ++ "text/last", "new" }, .{ "game/last", "old" },             .{ stage ++ "placing.txt", "replaces\tunfinished/text/words\twords\nadds\tunfinished/text/more\tmore\nreplaces\tunfinished/text/last\tlast\nend\n" },
    }) |file| try dir.writeFile(testing.io, .{ .sub_path = file[0], .data = file[1] });
    _ = try leftovers.note(fixture.launcher.settings, arena, try fixture.path("game/launcher.partial"));
    try fixture.launcher.settings.save(testing.io);
    try fixture.restart();
    try fixture.launcher.begin();
    try fixture.settle();
    for ([_][]const u8{ "game/words", "game/last" }) |name| try testing.expectEqualStrings("old", try dir.readFileAlloc(testing.io, name, arena, .unlimited));
    for ([_][]const u8{ "game/more", "game/launcher.partial" }) |name| try testing.expectError(error.FileNotFound, dir.access(testing.io, name, .{}));
    try testing.expectEqual(0, (try leftovers.all(fixture.launcher.settings, arena)).len);
}

/// Makes the installation shown one whose folder the launcher made.
fn makeOwn(launcher: *Launcher) !void {
    const installed = launcher.installation().?;
    const origin = (try disk.originAt(testing.io, installed.folder)).?;
    try launcher.library.relocate(installed.id, installed.folder, origin);
    launcher.library.setOrigin(installed.id, origin);
    try launcher.library.setCondition(installed.id, .writable);
    try launcher.settings.save(testing.io);
}

test "the files of a folder the launcher made are deleted, with the installation" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try fixture.pickBoth("other");
    try fixture.pickBoth("game");
    const id = try fixture.program.arena().dupe(u8, launcher.installation().?.id);
    // The player's own folder.
    try launcher.delete(id);
    try testing.expectEqual(null, launcher.deleting);
    try dir.access(testing.io, "game/game.dat", .{});

    try makeOwn(launcher);
    try launcher.delete(id);
    try testing.expect(!launcher.canPick() and !launcher.canPlay());
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "game", .{}));
    try fixture.restart();
    try testing.expectEqual(1, launcher.library.items.items.len);
    try testing.expectEqualStrings(try fixture.path("other"), launcher.installation().?.folder);
    try dir.access(testing.io, "other/game.dat", .{});
}

test "a folder that holds the engine, another installation, the launcher's files or the user's isn't deleted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    const Inside = enum { program, installation, data, guarded };
    for (std.enums.values(Inside)) |inside| {
        // The fixture's own folder holds the engine's program and the launcher's data.
        const name = @tagName(inside);
        try fixture.pickBoth(name);
        const folder = launcher.installation().?.folder;
        const kept = switch (inside) {
            .program => kept: {
                const program = try std.fs.path.join(fixture.program.arena(), &.{ folder, std.fs.path.basename(fixture.program.path) });
                try Io.Dir.cwd().copyFile(fixture.program.path, Io.Dir.cwd(), program, testing.io, .{});
                try dir.writeFile(testing.io, .{ .sub_path = "program/version.stdout.txt", .data = "engine 1.1.0-rc.9\n" });
                try launcher.pickEngine(program);
                try fixture.settle();
                break :kept program;
            },
            .installation => kept: {
                const id = launcher.installation().?.id;
                try fixture.pickBoth("installation/second");
                try launcher.select(id);
                break :kept try fixture.path("installation/second");
            },
            .data => kept: {
                try dir.writeFile(testing.io, .{ .sub_path = "game.dat", .data = "" });
                try launcher.library.relocate(launcher.installation().?.id, fixture.program.folder, null);
                break :kept try fixture.path("data");
            },
            .guarded => kept: {
                try dir.createDirPath(testing.io, "guarded/home");
                launcher.guarded = try fixture.program.arena().dupe([]const u8, &.{try fixture.path("guarded/home")});
                break :kept launcher.guarded[0];
            },
        };
        try makeOwn(launcher);
        const id = launcher.installation().?.id;
        try launcher.delete(id);
        try testing.expect(launcher.deleting != null);
        try fixture.settle();
        try fixture.expectNotice(.delete_refused);
        try testing.expect(std.mem.find(u8, launcher.notice.?.text, kept) != null);
        const installed = launcher.library.find(id).?;
        try testing.expect(installed.made != null and !installed.incomplete);
        try fixture.expectState(.ready);
        const file = try std.fs.path.join(fixture.program.arena(), &.{ installed.folder, "game.dat" });
        try Io.Dir.cwd().access(testing.io, file, .{});
        if (inside == .data) try launcher.remove(id);
    }
    launcher.guarded = &.{};
}

test "a folder that holds an engine which an archive just brought isn't deleted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try launcher.pickEngine(try fixture.makeArchive("given.zip", .{}));
    try fixture.settle();
    const program = launcher.engine().?.program;
    // The game is in the engine's own folder, which holds no other place that has to stay.
    const folder = std.fs.path.dirname(program).?;
    const file = try std.fs.path.join(fixture.program.arena(), &.{ folder, "game.dat" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = "" });
    const id = launcher.installation().?.id;
    try launcher.library.relocate(id, folder, null);
    try makeOwn(launcher);
    try launcher.delete(id);
    try testing.expect(launcher.deleting != null);
    try fixture.settle();
    try fixture.expectNotice(.delete_refused);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, program) != null);
    for ([_][]const u8{ program, file }) |path| try Io.Dir.cwd().access(testing.io, path, .{});
    try testing.expect(!launcher.library.find(id).?.incomplete);
}

test "an archive is never added while an installation is copied or deleted, nor the other way round" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try makeOwn(launcher);
    const id = launcher.installation().?.id;
    // Its program never answers.
    const archive = try fixture.makeArchive("given.zip", .{ .holds = true });
    try launcher.pickEngine(archive);
    try launcher.delete(id);
    try launcher.duplicate(fixture.program.folder);
    try testing.expect(launcher.deleting == null and launcher.copying == null);
    launcher.checking.?.job.cancel();
    // Until it has stopped, too.
    try launcher.delete(id);
    try testing.expectEqual(null, launcher.deleting);
    try fixture.settle();
    try dir.access(testing.io, "game/game.dat", .{});

    try launcher.duplicate(fixture.program.folder);
    try launcher.pickEngine(archive);
    try testing.expect(launcher.copying != null and launcher.checking == null);
    try fixture.settle();
    try launcher.delete(id);
    try launcher.pickEngine(archive);
    try testing.expect(launcher.deleting != null and launcher.checking == null);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "game", .{}));
    try dir.access(testing.io, "game 2/game.dat", .{});
}

test "an engine that is downloaded stays when the installation it is for is deleted meanwhile" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{});
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try makeOwn(launcher);
    launcher.network = network.network();
    try launcher.download();
    try launcher.delete(launcher.installation().?.id);
    try testing.expect(launcher.getting != null and launcher.deleting != null);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(null, launcher.installation());
    try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "game", .{}));
    try Io.Dir.cwd().access(testing.io, launcher.engine().?.program, .{});
    try testing.expect(launcher.engine().?.isUsable());
}

test "nothing is deleted while the game runs, nor when the settings can't tell" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try makeOwn(launcher);
    const id = launcher.installation().?.id;
    try fixture.program.hold();
    try launcher.play();
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    try launcher.delete(id);
    try testing.expectEqual(null, launcher.deleting);
    try fixture.program.release();
    try fixture.settle();
    try dir.access(testing.io, "game/game.dat", .{});

    launcher.settings.unread = error.AccessDenied;
    try launcher.delete(id);
    try fixture.settle();
    try fixture.expectNotice(.delete_unkept);
    try fixture.expectState(.ready);
    try dir.access(testing.io, "game/game.dat", .{});
}

test "the last word before files are deleted is no when something changed since" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try makeOwn(launcher);
    const installed = launcher.installation().?;
    // Nothing runs that would delete: this is the answer alone.
    const asked: Launcher.Deleting = .{ .job = undefined, .id = installed.id, .folder = installed.folder, .incomplete = false };
    var other = asked;
    other.id = "other";
    try testing.expect(!try launcher.allowDelete(other));
    other = asked;
    other.folder = try fixture.path("elsewhere");
    try testing.expect(!try launcher.allowDelete(other));
    launcher.left_running = .{};
    try testing.expect(!try launcher.allowDelete(asked));
    launcher.left_running = null;
    launcher.library.setOrigin(installed.id, .{ .folder = 1, .born = 1 });
    try testing.expect(!try launcher.allowDelete(asked));
    try launcher.library.relocate(installed.id, installed.folder, null);
    try testing.expect(!try launcher.allowDelete(asked));
    try testing.expect(!try isMarked(fixture));
    try testing.expect(!launcher.installation().?.incomplete);

    try makeOwn(launcher);
    try testing.expect(try launcher.allowDelete(asked));
    try testing.expect(try isMarked(fixture));
}

test "an installation that can't be deleted whole stays in the list, and can be deleted later" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try makeOwn(launcher);
    const id = launcher.installation().?.id;
    try dir.createDirPath(testing.io, "game/saves");
    try dir.writeFile(testing.io, .{ .sub_path = "game/saves/save", .data = "" });
    const saves = try fixture.path("game/saves");
    const windows = @import("builtin").os.tag == .windows;
    var held_file: ?Io.File = null;
    if (windows) {
        held_file = try stand_in.holdFile(try fixture.path("game/saves/save"));
    } else if (!try stand_in.setWritable(testing.io, saves, false)) return error.SkipZigTest;

    try launcher.delete(id);
    try fixture.settle();
    try fixture.expectNotice(.delete_failed);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, "save") != null);
    try dir.access(testing.io, "game/saves/save", .{});
    // The game's own file may have gone before or not, and the state tells the truth of it.
    const whole = if (dir.access(testing.io, "game/game.dat", .{})) |_| true else |_| false;
    try fixture.restart();
    try fixture.expectState(if (whole) .ready else .incomplete);

    if (held_file) |file| file.close(testing.io) else _ = try stand_in.setWritable(testing.io, saves, true);
    try launcher.delete(launcher.installation().?.id);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(null, launcher.installation());
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "game", .{}));
}

/// Gives the launcher a data folder, an engine and the discs whose texts are `discs`, and waits for the
/// folder it proposes.
fn prepareInstall(fixture: *Fixture, discs: []const []const u8) !void {
    const launcher = &fixture.launcher;
    if (launcher.engine() == null) try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    for (discs, 0..) |text, index| {
        const name = try std.fmt.allocPrint(fixture.program.arena(), "{d}.img", .{index});
        try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = text });
        try launcher.pickDisc(index, try fixture.path(name));
        try fixture.settle();
    }
    try launcher.proposeDestination();
    try fixture.settle();
}

/// Lets the frames pass until `launcher` runs an install that has done its first acts.
fn waitInstall(fixture: *Fixture) !void {
    for (0..2000) |_| {
        try fixture.launcher.update();
        if (fixture.launcher.installing) |installing| if (!installing.over and installing.flow.lines.items.len > 0) return;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

/// What the settings' file says of the installation's mark now.
fn isMarked(fixture: *Fixture) !bool {
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, try fixture.path("data/launcher.ini"), fixture.program.arena(), .unlimited);
    return std.mem.find(u8, text, "Incomplete=yes") != null or std.mem.find(u8, text, "Incomplete = yes") != null;
}

test "an install goes in the folder of games the program gives, made only once it starts" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const games = try fixture.path("home" ++ std.fs.path.sep_str ++ "Games");
    launcher.games_folder = games;
    try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
    const folder = try std.fs.path.join(fixture.program.arena(), &.{ games, "Stand-in" });
    try testing.expectEqualStrings(folder, launcher.destination.?.path);
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, games, .{}));
}

test "an install that succeeds makes a shortcut, which the player can take away" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    var desk: desktop.Desk = .{};
    defer desk.deinit();
    launcher.shortcut.maker = desk.maker();
    try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
    try launcher.install();
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .done);
    try testing.expectEqual(1, desk.files.items.len);
    try testing.expectEqualStrings("desk/" ++ stand_in.game.name, launcher.shortcut.made.?);
    try launcher.setShortcut(false);
    try testing.expectEqual(0, desk.files.items.len);
    try testing.expectEqual(null, launcher.shortcut.made);
}

test "--play starts the game once, and leaves the preference as it is" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try fixture.program.reply("play", .{});
    fixture.close();
    try fixture.open();
    launcher.network = network.network();
    launcher.start_delay = .zero;
    launcher.plays_at_start = true;
    try launcher.begin();
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    try testing.expectEqual(Launcher.Turn.ended, try fixture.waitTurn());
    try testing.expect(!launcher.preferences().start_game);
}

test "the game is installed from its discs, and can be played" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try prepareInstall(fixture, &.{"disc 1"});
    const folder = try fixture.path("data" ++ std.fs.path.sep_str ++ "games" ++ std.fs.path.sep_str ++ "Stand-in");
    try testing.expectEqualStrings(folder, launcher.destination.?.path);
    // It needs both discs.
    try testing.expect(!try launcher.canInstall());
    try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
    try testing.expect(try launcher.canInstall());
    // Looking left nothing.
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, folder, .{}));

    try launcher.install();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.installing.?.flow.phase == .done);
    const installed = launcher.installation().?;
    try testing.expectEqualStrings(folder, installed.folder);
    try testing.expect(installed.made != null and !installed.incomplete);
    try testing.expect(launcher.canPlay());
    try testing.expect(!try isMarked(fixture));
    try testing.expect(launcher.discs.status(0) == .empty);
    try Io.Dir.cwd().access(testing.io, launcher.installing.?.flow.log.?, .{});
    try fixture.restart();
    try fixture.expectState(.ready);
    try testing.expect(launcher.installation().?.made != null);
    try testing.expectEqualStrings(stand_in.releases[0].name, launcher.installation().?.release.?);

    // The next one goes beside it.
    try prepareInstall(fixture, &.{"whole"});
    try testing.expectEqualStrings("Stand-in 2", std.fs.path.basename(launcher.destination.?.path));
}

test "an installation is marked before the installer runs, and until it succeeds" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    // What it leaves looks like the game.
    stand_in.script = .{ .acts = &.{ .make_game, .{ .say = "  game.dat" }, .stay } };
    try prepareInstall(fixture, &.{"whole"});
    // An empty folder that was there isn't one the launcher made.
    const folder = try fixture.path("mine");
    try Io.Dir.cwd().createDirPath(testing.io, folder);
    try launcher.pickDestination(folder);
    try fixture.settle();
    try launcher.install();
    try waitInstall(fixture);
    try testing.expect(try isMarked(fixture));
    try testing.expect(launcher.installation().?.made == null);
    try testing.expectEqual(.install, launcher.unfinished().?);
    // Nothing else touches the installation or the engine meanwhile.
    try testing.expect(!launcher.canPick() and !launcher.canPlay() and !launcher.canDownload());
    try launcher.remove(launcher.installation().?.id);
    try testing.expect(launcher.installation() != null);

    launcher.cancelInstall();
    try testing.expectEqual(null, launcher.unfinished());
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .canceled);
    try fixture.expectState(.incomplete);
    try testing.expect(!launcher.canPlay());

    // Installing again there goes over it.
    stand_in.script = .{};
    try launcher.pickDestination(folder);
    try fixture.settle();
    try testing.expect(launcher.destination.?.found == .unfinished);
    try launcher.install();
    try fixture.settle();
    try fixture.expectState(.ready);
    try testing.expectEqual(1, launcher.library.items.items.len);
    try testing.expect(launcher.installation().?.made == null);
}

test "closing the launcher stops the install, which is incomplete at the next start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .say = "  game.dat" }, .stay } };
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    try waitInstall(fixture);
    try fixture.restart();
    try fixture.expectState(.incomplete);
    try testing.expect(launcher.installation().?.made != null);
    // The same folder is proposed again.
    try launcher.proposeDestination();
    try fixture.settle();
    try testing.expectEqualStrings(launcher.installation().?.folder, launcher.destination.?.path);
}

test "an install that fails says why, in the installer's words too" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .outcome = .{ .failed = .{ .why = .full, .said = "NoSpaceLeft" } } };
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    try fixture.settle();
    try fixture.expectNotice(.install_failed);
    try testing.expectEqualStrings("NoSpaceLeft", launcher.notice.?.said.?);
    try testing.expect(launcher.installing.?.flow.phase.failed.why == .full);
    try fixture.expectState(.incomplete);
    try testing.expect(try isMarked(fixture));
    // The discs stay, to try again.
    try testing.expect(launcher.discs.status(0) == .found);
}

test "an install does what its options ask, and the next one starts without them" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .tell_request, .make_game } };
    try prepareInstall(fixture, &.{"unknown"});
    try testing.expect(!try launcher.canInstall());
    try launcher.setOption(stand_in.option.without_disc_2, .{ .toggle = true });
    try testing.expect(!try launcher.canInstall());
    try launcher.setOption(stand_in.option.unknown_release, .{ .toggle = true });
    try launcher.setOption(stand_in.option.translation, .{ .path = "/texts/es" });
    try testing.expect(try launcher.canInstall());
    try launcher.install();
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .done);
    try testing.expectEqualStrings("0 unknown, /texts/es", launcher.installing.?.flow.lines.items[0]);
    for (0..stand_in.game.options.len) |index| try testing.expect(!launcher.discs.options.isOn(index));

    try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
    try launcher.install();
    try fixture.settle();
    try testing.expectEqualStrings("0 1 First release, no translation", launcher.installing.?.flow.lines.items[0]);
}

test "a folder that isn't fit is refused before anything is written" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try prepareInstall(fixture, &.{"whole"});
    try launcher.pickDestination(try fixture.makeGame("game"));
    try fixture.settle();
    try testing.expect(launcher.destination.?.found == .game);
    try testing.expect(!try launcher.canInstall());
    try launcher.addFromDestination();
    try fixture.settle();
    try testing.expectEqualStrings("game", std.fs.path.basename(launcher.installation().?.folder));

    try prepareInstall(fixture, &.{"huge"});
    const folder = try fixture.path("new");
    try launcher.pickDestination(folder);
    try fixture.settle();
    try testing.expect(launcher.destination.?.found == .no_room);
    // It is looked at again, since the player may have made room.
    try launcher.install();
    try fixture.settle();
    try testing.expect(launcher.destination.?.found == .no_room);
    try testing.expectEqual(null, launcher.installing);
    try testing.expectEqual(1, launcher.library.items.items.len);
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, folder, .{}));
}

test "without a list that can be saved, nothing is installed" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try prepareInstall(fixture, &.{"whole"});
    // A folder stands where the settings' file goes.
    const file = try fixture.path("data/launcher.ini");
    try Io.Dir.cwd().deleteFile(testing.io, file);
    try Io.Dir.cwd().createDirPath(testing.io, file);
    const folder = try fixture.program.arena().dupe(u8, launcher.destination.?.path);
    try launcher.install();
    try fixture.settle();
    try fixture.expectNotice(.install_unkept);
    try testing.expectEqual(null, launcher.installing);
    try testing.expectEqual(null, launcher.installation());
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, folder, .{}));
}

test "an install that asks for a disc goes on with the answer" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .{ .say = "one" }, .{ .ask = 1 }, .make_game } };
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.installing) |installing| if (installing.flow.phase == .waiting) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    try testing.expectEqual(1, launcher.installing.?.flow.phase.waiting);
    try launcher.answerInstall(.{ .path = "/discs/two" });
    try fixture.settle();
    try testing.expectEqualStrings("/discs/two", launcher.installing.?.flow.lines.items[1]);
    try fixture.expectState(.ready);
}

test "a resumed install has the options it was given" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .whole = 0 }, .{ .say = "  game.dat" }, .stay } };
    try prepareInstall(fixture, &.{"unknown"});
    try launcher.setOption(stand_in.option.without_disc_2, .{ .toggle = true });
    try launcher.setOption(stand_in.option.unknown_release, .{ .toggle = true });
    try launcher.setOption(stand_in.option.translation, .{ .path = "/texts/es" });
    try launcher.install();
    try waitInstall(fixture);
    launcher.cancelInstall();
    try fixture.settle();
    try fixture.restart();
    stand_in.script = .{ .acts = &.{ .tell_request, .make_game } };
    try launcher.resumeInstall(launcher.installation().?.id, true);
    try settleResumed(fixture);
    try fixture.expectState(.ready);
    // The disc that was copied whole, then what the install is asked for.
    try testing.expectEqualStrings("medium 0 is there", launcher.installing.?.flow.lines.items[0]);
    try testing.expectEqualStrings("0 unknown, /texts/es", launcher.installing.?.flow.lines.items[1]);
    for (0..stand_in.game.options.len) |index| try testing.expectEqual(null, try launcher.library.installOptionOf(launcher.installation().?.id, index));
}

test "an install that waits for a disc can be cancelled, then resumed" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .whole = 0 }, .{ .ask = 1 } } };
    try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
    try launcher.install();
    _ = try waitQuestion(fixture);
    launcher.cancelInstall();
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .canceled);
    // An answer that comes too late changes nothing.
    try launcher.answerInstall(.{ .path = "/discs/two" });
    try fixture.settle();
    try fixture.expectState(.incomplete);
    stand_in.script = .{};
    try launcher.resumeInstall(launcher.installation().?.id, true);
    try settleResumed(fixture);
    try fixture.expectState(.ready);
}

test "an install from one drive that is cancelled while it waits for disc 2 asks for it again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    const launcher = &fixture.launcher;
    launcher.drives.mounted = fake.mounted();
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .whole = 0 }, .{ .ask = 1 } } };
    try prepareInstall(fixture, &.{});
    try fake.insert("d", "disc 1");
    launcher.preparing = true;
    try waitField(fixture, 0, true);
    try launcher.install();
    launcher.preparing = false;
    try testing.expectEqual(1, try waitQuestion(fixture));
    launcher.cancelInstall();
    // The disc that comes too late isn't an answer.
    try testing.expectEqual(null, launcher.awaited());
    try fake.insert("d", "disc 2");
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .canceled);
    try fixture.expectState(.incomplete);

    try fixture.restart();
    launcher.drives.mounted = fake.mounted();
    try fake.insert("d", "disc 1");
    try launcher.resumeInstall(launcher.installation().?.id, true);
    launcher.preparing = true;
    try testing.expectEqual(1, try waitQuestion(fixture));
    launcher.preparing = false;
    try testing.expectEqualStrings("medium 0 is there", launcher.installing.?.flow.lines.items[0]);
    try fake.insert("d", "disc 2");
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .done);
    try fixture.expectState(.ready);
}

test "an install from one drive goes on without disc 1 once it is copied whole" {
    // What is in the drive when it is resumed.
    for ([_]?[]const u8{ "disc 2", null, "disc 1" }) |inside| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        var fake: stand_in.Drives = try .init();
        defer fake.deinit();
        const launcher = &fixture.launcher;
        launcher.drives.mounted = fake.mounted();
        defer stand_in.script = .{};
        stand_in.script = .{ .acts = &.{ .make_game, .{ .whole = 0 }, .{ .ask = 1 } } };
        try prepareInstall(fixture, &.{});
        try fake.insert("d", "disc 1");
        launcher.preparing = true;
        try waitField(fixture, 0, true);
        try launcher.install();
        try testing.expectEqual(1, try waitQuestion(fixture));
        launcher.cancelInstall();
        try fixture.settle();
        launcher.preparing = false;
        if (inside) |text| try fake.insert("d", text) else try fake.eject("d");

        try fixture.restart();
        launcher.drives.mounted = fake.mounted();
        // Nothing but the drive holds a disc, so the installer asks only when it lacks disc 2.
        stand_in.script = .{ .acts = &.{ .tell_request, .make_game } };
        try launcher.resumeInstall(launcher.installation().?.id, true);
        launcher.preparing = true;
        try settleResumed(fixture);
        launcher.preparing = false;
        try fixture.settle();
        try testing.expectEqual(null, launcher.notice);
        try fixture.expectState(.ready);
        const lines = launcher.installing.?.flow.lines.items;
        try testing.expectEqualStrings("medium 0 is there", lines[0]);
        const given = inside orelse "";
        try testing.expect(std.mem.startsWith(u8, lines[1], if (std.mem.eql(u8, given, "disc 2")) "1 " else if (given.len > 0) "0 " else "unknown"));
        try testing.expectEqual(contract.MediaSet.empty, launcher.discs.copied);
        // The release was known from disc 1.
        try testing.expectEqualStrings(stand_in.releases[0].name, launcher.installation().?.release.?);
    }
}

test "a resumed install is told which discs are copied, unless something else is given" {
    const Change = enum { none, disc, engine, translation };
    for (std.enums.values(Change)) |change| for ([_]bool{ false, true }) |closes| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        const launcher = &fixture.launcher;
        defer stand_in.script = .{};
        stand_in.script = .{ .acts = &.{ .make_game, .{ .whole = 0 }, .{ .say = "  game.dat" }, .stay } };
        try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
        if (change == .translation) try launcher.setOption(stand_in.option.translation, .{ .path = "/texts/es" });
        try launcher.install();
        try waitInstall(fixture);
        // Until it stops, the settings don't say it.
        try testing.expectEqual(0, launcher.installation().?.whole.len);
        // The player cancels it, or closes the launcher while it runs.
        if (!closes) {
            launcher.cancelInstall();
            try fixture.settle();
        }
        try fixture.restart();
        try testing.expect(launcher.installation().?.whole[0] != null);

        stand_in.script = .{ .acts = &.{ .{ .say = "all" }, .make_game } };
        if (change == .engine) try launcher.library.setWhole(launcher.installation().?.id, &.{0}, "Stand-in Engine 1.0.9");
        try launcher.resumeInstall(launcher.installation().?.id, change == .none);
        if (change == .none) try settleResumed(fixture) else {
            try fixture.settle();
            // Its files may be there, and the player wants the game's own.
            if (change == .translation) try launcher.setOption(stand_in.option.translation, .{ .path = "" });
            if (change == .disc) {
                try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "other.img", .data = "disc 1" });
                try launcher.pickDisc(0, try fixture.path("other.img"));
            }
            try fixture.settle();
            try launcher.install();
            try fixture.settle();
        }
        try fixture.expectState(.ready);
        try testing.expectEqualStrings(if (change == .none) "medium 0 is there" else "all", launcher.installing.?.flow.lines.items[0]);
        try testing.expectEqual(0, launcher.installation().?.whole.len);
    };
}

/// Lets the frames pass until the install waits for a disc, and returns which.
fn waitQuestion(fixture: *Fixture) !usize {
    for (0..2000) |_| {
        try fixture.launcher.update();
        if (fixture.launcher.awaited()) |medium| return medium;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

/// Lets the frames pass until the field `index` holds something, or nothing.
fn waitField(fixture: *Fixture, index: usize, holds: bool) !void {
    for (0..2000) |_| {
        try fixture.launcher.update();
        if ((fixture.launcher.discs.pathOf(index) != null) == holds) return;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "with one drive, the install asks for the second disc and goes on by itself once it is in" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    const launcher = &fixture.launcher;
    launcher.drives.mounted = fake.mounted();
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .{ .step = 0 }, .make_game, .{ .step = 1 }, .{ .ask = 1 } } };
    try prepareInstall(fixture, &.{});
    // Nobody looks before the player prepares an install.
    try testing.expectEqual(0, fake.lists.load(.monotonic));
    try fake.insert("d", "disc 1");
    launcher.preparing = true;
    try waitField(fixture, 0, true);
    try testing.expect(launcher.discs.isAskedLater(1));
    try testing.expect(try launcher.canInstall());
    try launcher.install();
    launcher.preparing = false;
    try testing.expectEqual(1, try waitQuestion(fixture));
    try testing.expect(try isMarked(fixture));

    // The disc that is still there isn't an answer.
    while (launcher.drives.found == null) {
        try launcher.update();
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try testing.expectEqual(1, launcher.awaited().?);
    try fake.insert("d", "disc 2");
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .done);
    try testing.expectEqualStrings(try fake.path("d"), launcher.installing.?.flow.lines.items[0]);
    try fixture.expectState(.ready);
    try launcher.update();
    try testing.expect(launcher.drives.isStopped() or launcher.drives.leaving != null);
}

test "the player goes on without the second disc, and the game can be played" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    const launcher = &fixture.launcher;
    launcher.drives.mounted = fake.mounted();
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .ask = 1 }, .{ .warn = .{ .without_medium = 1 } } } };
    try prepareInstall(fixture, &.{});
    try fake.insert("d", "disc 1");
    launcher.preparing = true;
    try waitField(fixture, 0, true);
    try launcher.install();
    launcher.preparing = false;
    _ = try waitQuestion(fixture);
    try launcher.answerInstall(.without);
    try fixture.settle();
    try testing.expectEqualStrings("without", launcher.installing.?.flow.lines.items[0]);
    try testing.expectEqual(1, launcher.installing.?.flow.warnings.items.len);
    try fixture.expectState(.ready);
    try testing.expect(!try isMarked(fixture));
    try testing.expect(launcher.canPlay());
}

test "the options of an install go with a disc in a drive, given as a folder" {
    for ([_]bool{ false, true }) |without| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        var fake: stand_in.Drives = try .init();
        defer fake.deinit();
        const launcher = &fixture.launcher;
        launcher.drives.mounted = fake.mounted();
        defer stand_in.script = .{};
        stand_in.script = .{ .acts = if (without) &.{ .tell_request, .make_game } else &.{ .tell_request, .make_game, .{ .ask = 1 } } };
        try prepareInstall(fixture, &.{});
        try fake.insert("d", "unknown");
        launcher.preparing = true;
        try waitField(fixture, 0, true);
        try testing.expect(!try launcher.canInstall());
        try launcher.setOption(stand_in.option.unknown_release, .{ .toggle = true });
        try launcher.setOption(stand_in.option.translation, .{ .path = "/texts/es" });
        try launcher.setOption(stand_in.option.without_disc_2, .{ .toggle = without });
        // The player names the drive for the other field.
        launcher.clearDisc(0);
        try launcher.pickDisc(1, try fake.path("d"));
        try testing.expect(launcher.discs.isInDrive(0));
        try testing.expectEqual(!without, launcher.discs.isAskedLater(1));
        try launcher.install();
        launcher.preparing = false;
        if (!without) {
            try testing.expectEqual(1, try waitQuestion(fixture));
            try fake.insert("d", "disc 2");
        }
        try fixture.settle();
        try testing.expect(launcher.installing.?.flow.phase == .done);
        try testing.expectEqualStrings("0 unknown, /texts/es", launcher.installing.?.flow.lines.items[0]);
        try testing.expect(!launcher.discs.options.has(.unknown_release));
    }
}

test "discs in two drives, or one that holds it all, are installed without a question" {
    for ([_][]const []const u8{ &.{ "disc 1", "disc 2" }, &.{"whole"} }) |discs| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        var fake: stand_in.Drives = try .init();
        defer fake.deinit();
        const launcher = &fixture.launcher;
        launcher.drives.mounted = fake.mounted();
        try prepareInstall(fixture, &.{});
        for (discs, "de"[0..discs.len]) |text, letter| try fake.insert(&.{letter}, text);
        launcher.preparing = true;
        try waitField(fixture, 0, true);
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        defer memory.deinit();
        const request = (try launcher.discs.request(memory.allocator())).?;
        try testing.expect(!request.asks);
        try testing.expectEqual(discs.len, request.sources.len);
        try launcher.install();
        while (launcher.installing == null) {
            try launcher.update();
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        // Nothing reads the drives while the install does.
        try testing.expect(launcher.drives.isStopped());
        launcher.preparing = false;
        try fixture.settle();
        try testing.expect(launcher.installing.?.flow.phase == .done);
    }
}

test "the discs in the drives are followed while the player prepares an install" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    const launcher = &fixture.launcher;
    launcher.drives.mounted = fake.mounted();
    try prepareInstall(fixture, &.{});
    try fake.insert("d", "disc 1");
    launcher.preparing = true;
    try waitField(fixture, 0, true);
    try fake.eject("d");
    try waitField(fixture, 0, false);
    // An image that the player chose stays, and the drive's disc takes its place when asked to.
    try prepareInstall(fixture, &.{"disc 1"});
    try fake.insert("e", "disc 1");
    while (if (launcher.drives.found) |found| found.len == 0 else true) {
        try launcher.update();
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try testing.expect(!launcher.discs.isInDrive(0));
    try launcher.takeDrive(0);
    try testing.expect(launcher.discs.isInDrive(0));
    // What was there may be gone when the player comes back.
    launcher.preparing = false;
    try launcher.update();
    try fake.eject("e");
    launcher.preparing = true;
    try waitField(fixture, 0, false);
}

test "an install, a copy and a deletion never run together" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .say = "  game.dat" }, .stay } };
    try fixture.pickBoth("game");
    try makeOwn(launcher);
    const other = try arena.dupe(u8, launcher.installation().?.id);
    try prepareInstall(fixture, &.{"whole"});
    try testing.expect(try launcher.canInstall());

    // An install waits for a copy, then for a deletion, and so do the game's settings.
    const wish: Sheet.Wish = .{ .set = .{ .setting = &stand_in.music, .value = .{ .range = 1 } } };
    try testing.expect(launcher.canSetGame());
    try launcher.duplicate(fixture.program.folder);
    try testing.expect(!launcher.canSetGame());
    try launcher.setGame(wish);
    const copied = try arena.dupe(u8, launcher.copying.?.id);
    try launcher.install();
    try testing.expect(launcher.copying != null and launcher.checking == null);
    try fixture.settle();
    try testing.expectEqualStrings(other, copied);
    const second = try arena.dupe(u8, launcher.installation().?.id);
    try launcher.delete(second);
    try testing.expect(!launcher.canSetGame());
    try launcher.setGame(wish);
    try launcher.install();
    try testing.expect(launcher.deleting != null and launcher.checking == null);
    try fixture.settle();
    try testing.expectEqual(null, launcher.library.find(second));

    // They wait for an install, from its first look at the folder until it has stopped.
    try launcher.install();
    try testing.expect(launcher.checking != null);
    try launcher.delete(other);
    try testing.expectEqual(null, launcher.deleting);
    try waitInstall(fixture);
    const installed = try arena.dupe(u8, launcher.installation().?.id);
    const folder = launcher.installing.?.folder;
    for ([_]bool{ false, true }) |cancels| {
        if (cancels) launcher.cancelInstall();
        for ([_][]const u8{ installed, other }) |id| try launcher.delete(id);
        try launcher.duplicate(fixture.program.folder);
        try launcher.copyTo(fixture.program.folder);
        try testing.expect(!launcher.canSetGame());
        try launcher.setGame(wish);
        try testing.expect(launcher.deleting == null and launcher.copying == null);
        // Even for the installation in it, the folder has to stay.
        const kept = try launcher.keptPlaces(arena, installed);
        for (kept) |place| {
            if (std.mem.eql(u8, place, folder)) break;
        } else return error.TestExpectedKept;
    }
    try fixture.settle();
    try fixture.expectState(.incomplete);
    try Io.Dir.cwd().access(testing.io, folder, .{});
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, try std.fs.path.join(arena, &.{ folder, "game.ini" }), .{}));
    try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "game/game.ini", .{}));

    // Once it is over, what it left can go.
    try launcher.delete(installed);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, folder, .{}));
    try fixture.program.tmp.dir.access(testing.io, "game/game.dat", .{});
}

test "nothing is installed until what a copy left is deleted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try prepareInstall(fixture, &.{"whole"});
    try dir.createDirPath(testing.io, "one.partial/unfinished/copy");
    _ = try leftovers.note(launcher.settings, fixture.program.arena(), try fixture.path("one.partial"));
    try testing.expect(try launcher.canInstall());
    try launcher.begin();
    try testing.expect(launcher.cleaning.items.len > 0);
    try testing.expect(!try launcher.canInstall());
    try fixture.settle();
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "one.partial", .{}));
    try testing.expect(try launcher.canInstall());
}

test "closing asks first while the files of an installation are deleted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try makeOwn(launcher);
    try testing.expectEqual(null, launcher.unfinished());
    try launcher.delete(launcher.installation().?.id);
    try testing.expectEqual(.delete, launcher.unfinished().?);
    launcher.cancelDelete();
    try testing.expectEqual(null, launcher.unfinished());
    try fixture.settle();
    try testing.expectEqual(null, launcher.unfinished());
}

test "closing asks first while an archive is added" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    // Its program never answers.
    try launcher.pickEngine(try fixture.makeArchive("given.zip", .{ .holds = true }));
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.checking.?.unpacking) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    try testing.expectEqual(.archive, launcher.unfinished().?);
    launcher.cancelCheck();
    try testing.expectEqual(null, launcher.unfinished());
    try fixture.settle();
    try testing.expectEqual(null, launcher.unfinished());
}

/// Installs into the folder at `path`, and cancels once the installer has written something. The game is
/// from two discs, `0.img` and `1.img`.
fn cancelHalfway(fixture: *Fixture, path: []const u8) !void {
    const launcher = &fixture.launcher;
    stand_in.script = .{ .acts = &.{ .make_game, .{ .say = "  game.dat" }, .stay } };
    defer stand_in.script = .{};
    try prepareInstall(fixture, &.{ "disc 1", "disc 2" });
    try launcher.pickDestination(path);
    try fixture.settle();
    try launcher.install();
    try waitInstall(fixture);
    launcher.cancelInstall();
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .canceled);
    try fixture.expectState(.incomplete);
}

/// Lets the frames pass until the install that is taken up has started and is over, or can't start.
fn settleResumed(fixture: *Fixture) !void {
    try testing.expect(fixture.launcher.resuming != null);
    for (0..2000) |_| {
        try fixture.launcher.update();
        if (fixture.launcher.resuming == null) return fixture.settle();
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "a cancelled install is resumed after a restart, and the launcher still knows who made the folder" {
    for ([_]bool{ true, false }) |made| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        const launcher = &fixture.launcher;
        const dir = fixture.program.tmp.dir;
        if (!made) try dir.createDir(testing.io, "place", .default_dir);
        try cancelHalfway(fixture, try fixture.path("place"));
        try dir.deleteFile(testing.io, "place/game.dat");
        try fixture.restart();
        try fixture.expectState(.incomplete);
        try testing.expectEqual(made, launcher.installation().?.made != null);
        try testing.expect(launcher.state().?.allows(.resume_install));

        const id = launcher.installation().?.id;
        try launcher.resumeInstall(id, true);
        try settleResumed(fixture);
        try testing.expectEqual(null, launcher.notice);
        try fixture.expectState(.ready);
        try testing.expectEqual(1, launcher.library.items.items.len);
        try testing.expectEqual(made, launcher.installation().?.made != null);
        try testing.expectEqualStrings(try fixture.path("place"), launcher.installation().?.folder);
        try dir.access(testing.io, "place/game.dat", .{});
        // The discs are only kept until then.
        try testing.expectEqual(0, launcher.installation().?.discs.len);
        try testing.expect(!launcher.canResume(id));
        try fixture.restart();
        try testing.expectEqual(made, launcher.installation().?.made != null);
        try testing.expectEqual(0, launcher.installation().?.discs.len);
    }
}

test "an installation located where a whole game is takes that game as it is" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try cancelHalfway(fixture, try fixture.path("place"));
    const id = try fixture.program.arena().dupe(u8, launcher.installation().?.id);
    try dir.rename("place", dir, "moved", testing.io);
    const mine = try fixture.makeGame("mine");
    try fixture.restart();
    try fixture.expectState(.not_found);
    try launcher.locate(mine);
    try fixture.settle();
    try fixture.expectState(.ready);
    // Nothing would be installed over it.
    try testing.expect(!launcher.canResume(id));
    try testing.expect(!launcher.installation().?.isDeletable());
    try testing.expect(!try isMarked(fixture));

    // Where the install that stopped went, it is still one.
    try launcher.locate(try fixture.path("moved"));
    try fixture.settle();
    try fixture.expectState(.incomplete);
    try testing.expect(launcher.canResume(id));
}

test "a game put where an install stopped isn't installed over, nor deleted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try cancelHalfway(fixture, try fixture.path("place"));
    try testing.expect(launcher.installation().?.isDeletable());
    try dir.deleteTree(testing.io, "place");
    _ = try fixture.makeGame("place");
    try dir.writeFile(testing.io, .{ .sub_path = "place/save", .data = "mine" });
    // The launcher that runs hasn't looked again.
    try launcher.delete(launcher.installation().?.id);
    try fixture.settle();
    try dir.access(testing.io, "place/save", .{});
    try fixture.expectNotice(.delete_refused);
    try fixture.restart();
    try testing.expect(!launcher.installation().?.isDeletable());
    try launcher.resumeInstall(launcher.installation().?.id, true);
    try settleResumed(fixture);
    try testing.expectEqual(null, launcher.installing);
    try testing.expect(launcher.destination.?.found == .game);
    // Added as it is, it can be played.
    try launcher.addFromDestination();
    try fixture.settle();
    try fixture.expectState(.ready);
    try testing.expectEqual(1, launcher.library.items.items.len);
}

test "what an install left stays incomplete once it is off the list and added again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try cancelHalfway(fixture, try fixture.path("place"));
    try launcher.remove(launcher.installation().?.id);
    try testing.expectEqual(null, launcher.installation());
    try launcher.pickFolder(try fixture.path("place"));
    try fixture.settle();
    try fixture.expectState(.incomplete);
    try fixture.restart();
    try fixture.expectState(.incomplete);
    // Even when the settings lost it.
    try launcher.library.setIncomplete(launcher.installation().?.id, false);
    try launcher.settings.save(testing.io);
    try fixture.restart();
    try fixture.expectState(.incomplete);
    try testing.expect(try isMarked(fixture));

    // An install that succeeds there leaves no sign of it.
    try prepareInstall(fixture, &.{"whole"});
    try launcher.pickDestination(try fixture.path("place"));
    try fixture.settle();
    try testing.expect(launcher.destination.?.found == .unfinished);
    try launcher.install();
    try fixture.settle();
    try fixture.expectState(.ready);
    var entries = (try dir.openDir(testing.io, "place", .{ .iterate = true })).iterate();
    defer entries.reader.dir.close(testing.io);
    while (try entries.next(testing.io)) |entry| try testing.expectEqualStrings("game.dat", entry.name);
}

test "a cancelled install is deleted only from a folder the launcher made" {
    for ([_]bool{ true, false }) |made| for ([_]bool{ false, true }) |restarts| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        const launcher = &fixture.launcher;
        const dir = fixture.program.tmp.dir;
        if (!made) try dir.createDir(testing.io, "place", .default_dir);
        try cancelHalfway(fixture, try fixture.path("place"));
        if (restarts) try fixture.restart();
        // Neither resuming nor cancelling again changes who made it.
        stand_in.script = .{ .acts = &.{ .{ .say = "again" }, .stay } };
        defer stand_in.script = .{};
        try launcher.resumeInstall(launcher.installation().?.id, true);
        try waitInstall(fixture);
        launcher.cancelInstall();
        try fixture.settle();
        try fixture.expectState(.incomplete);
        try testing.expectEqual(made, launcher.installation().?.isDeletable());
        try launcher.delete(launcher.installation().?.id);
        try fixture.settle();
        try testing.expectEqual(null, launcher.notice);
        if (made) {
            try testing.expectEqual(null, launcher.installation());
            try testing.expectError(error.FileNotFound, dir.access(testing.io, "place", .{}));
        } else {
            try fixture.expectState(.incomplete);
            try dir.access(testing.io, "place/game.dat", .{});
        }
    };
}

test "a disc that is gone is asked for again, and the install then starts in the same folder" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const dir = fixture.program.tmp.dir;
    try cancelHalfway(fixture, try fixture.path("place"));
    try dir.deleteFile(testing.io, "1.img");
    try fixture.restart();
    // Another installation is shown when it is taken up.
    const id = launcher.installation().?.id;
    try launcher.pickFolder(try fixture.makeGame("other"));
    try fixture.settle();
    try launcher.resumeInstall(id, true);
    try settleResumed(fixture);
    try testing.expectEqualStrings(id, launcher.installation().?.id);
    try fixture.expectState(.incomplete);
    try testing.expectEqual(null, launcher.installing);
    try testing.expect(launcher.discs.status(0).found == .medium);
    try testing.expect(launcher.discs.isWrong(1));
    try testing.expect(!try launcher.canInstall());
    try testing.expect(launcher.destination.?.found == .unfinished);

    try dir.writeFile(testing.io, .{ .sub_path = "moved.img", .data = "disc 2" });
    try launcher.pickDisc(1, try fixture.path("moved.img"));
    try fixture.settle();
    try launcher.install();
    try fixture.settle();
    try fixture.expectState(.ready);
    try testing.expectEqualStrings(try fixture.path("place"), launcher.installation().?.folder);
    try testing.expectEqual(2, launcher.library.items.items.len);
}

test "what the player changes meanwhile stops an install from being taken up by itself" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try cancelHalfway(fixture, try fixture.path("place"));
    const id = launcher.installation().?.id;
    // Asked not to start.
    try launcher.resumeInstall(id, false);
    try fixture.settle();
    try testing.expect(try launcher.canInstall());
    try testing.expect(launcher.installing.?.over);

    try launcher.resumeInstall(id, true);
    try launcher.pickDisc(0, try fixture.path("0.img"));
    try fixture.settle();
    try fixture.expectState(.incomplete);
    try testing.expect(launcher.installing.?.flow.phase == .canceled);
}

test "an install waits for an engine to be taken up, and never starts without it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try cancelHalfway(fixture, try fixture.path("place"));
    try Io.Dir.cwd().rename(fixture.program.path, .cwd(), try fixture.path("away"), testing.io);
    try fixture.restart();
    try launcher.resumeInstall(launcher.installation().?.id, true);
    try settleResumed(fixture);
    try testing.expectEqual(null, launcher.installing);
    try testing.expect(launcher.discs.status(0).found.nothing == .no_engine);
    try Io.Dir.cwd().rename(try fixture.path("away"), .cwd(), fixture.program.path, testing.io);
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try testing.expect(try launcher.canInstall());
}

test "no game is put where the launcher keeps its engines, and adding one again spares what is there" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    const archive = try fixture.makeArchive("given.zip", .{});
    try fixture.pickBoth("game");
    const game = launcher.installation().?.id;
    try launcher.pickEngine(archive);
    try fixture.settle();
    const program = launcher.engine().?.program;
    const place = std.fs.path.dirname(program).?;
    try stand_in.linkFolder(testing.io, try fixture.path("data/engines"), try fixture.path("link"));
    for ([_][]const u8{ place, try fixture.path("link"), try fixture.path("data") }) |parent| {
        try launcher.duplicate(parent);
        try fixture.settle();
        try fixture.expectNotice(.copy_failed);
        try launcher.copyTo(parent);
        try fixture.settle();
        try fixture.expectNotice(.copy_failed);
        try testing.expectEqualStrings(try fixture.path("game"), launcher.installation().?.folder);
    }
    try testing.expectEqual(1, launcher.library.items.items.len);

    try prepareInstall(fixture, &.{"whole"});
    for ([_][]const u8{ place, try fixture.path("link/new"), try fixture.path("data") }) |folder| {
        try launcher.pickDestination(folder);
        try fixture.settle();
        try testing.expect(launcher.destination.?.found == .reserved);
        try testing.expect(!try launcher.canInstall());
        try launcher.install();
        try testing.expectEqual(null, launcher.checking);
    }

    // One that got there all the same, such as by hand.
    const save = try std.fs.path.join(arena, &.{ place, "save" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = save, .data = "progress" });
    try launcher.pickEngine(archive);
    try fixture.settle();
    try fixture.expectNotice(.archive_refused);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, save) != null);
    for ([_][]const u8{ save, program }) |path| try Io.Dir.cwd().access(testing.io, path, .{});
    try testing.expect(launcher.engine().?.isUsable());

    // The folder of the games is a place like another.
    try launcher.duplicate(try fixture.path("data/games"));
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(!std.mem.eql(u8, launcher.installation().?.id, game));
}

test "the engine stays as it is while it installs the game, and nothing is installed while it changes" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .say = "  game.dat" }, .stay } };
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    _ = try network.publish(.{ .version = "1.3.0" });
    try fixture.restartOn(&network);
    try fixture.expectOffer("1.3.0", .update);
    try prepareInstall(fixture, &.{"whole"});
    try testing.expect(try launcher.canInstall());
    try testing.expect(launcher.canUpdate());

    const Moment = enum { prepared, runs, stops };
    for (std.enums.values(Moment)) |moment| {
        switch (moment) {
            .prepared => try launcher.install(),
            .runs => try waitInstall(fixture),
            .stops => launcher.cancelInstall(),
        }
        try testing.expect(!launcher.canChangeEngines() and !launcher.canUpdate() and !launcher.canDownload());
        try launcher.updateEngine();
        try launcher.goBack();
        try launcher.useVersion(try fixture.idOf("1.1.0"));
        for ([_][]const u8{ "1.1.0", "1.2.0" }) |version| try launcher.removeEngine(try fixture.idOf(version), true);
        try testing.expect(launcher.getting == null and launcher.removing == null);
        try fixture.expectEngine("1.2.0");
    }
    try fixture.settle();
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0" });
    // The installation follows the version in use, as any other does.
    try testing.expectEqual(null, launcher.installation().?.engine);

    try launcher.pickDestination(launcher.installation().?.folder);
    try fixture.settle();
    try testing.expect(try launcher.canInstall());
    try launcher.updateEngine();
    try testing.expect(launcher.getting != null);
    try testing.expect(!try launcher.canInstall());
    try launcher.install();
    try testing.expectEqual(null, launcher.checking);
    launcher.stopWaiting();
    try fixture.settle();
    try fixture.expectEngine("1.3.0");
    try testing.expect(try launcher.canInstall());
    try launcher.removeEngine(try fixture.idOf("1.2.0"), true);
    try testing.expect(launcher.removing != null);
    try testing.expect(!try launcher.canInstall());
    try fixture.settle();
    try testing.expect(try launcher.canInstall());
}

test "the game's settings are those of the version in use, after an update and after going back" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{"1.1.0"});
    try testing.expectFmt("1.1.0", "{f}", .{launcher.sheet().?.version.?});
    try fixture.updateThrough(&network, &.{"1.2.0"});
    try testing.expectFmt("1.2.0", "{f}", .{launcher.sheet().?.version.?});
    try launcher.goBack();
    try testing.expectFmt("1.1.0", "{f}", .{launcher.sheet().?.version.?});
}

/// A launcher without an engine, on a network that has one, with the folder to install in proposed.
fn waitForEngine(fixture: *Fixture, network: *StandInNetwork) !void {
    const launcher = &fixture.launcher;
    launcher.network = network.network();
    try launcher.proposeDestination();
    try fixture.settle();
    for ([_][]const u8{ "disc 1", "disc 2" }) |text| try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = text, .data = text });
}

test "an install asked for while the engine is on its way starts by itself" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{});
    const launcher = &fixture.launcher;
    try waitForEngine(fixture, &network);
    try launcher.begin();
    try launcher.pickDisc(0, try fixture.path("disc 1"));
    // It needs a second disc, as far as anyone can tell.
    try testing.expectEqual(.never, try launcher.installStart());
    try launcher.pickDisc(1, try fixture.path("disc 2"));
    try testing.expectEqual(.later, try launcher.installStart());
    try launcher.install();
    try testing.expect(launcher.install_waits);
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(!launcher.install_waits);
    try testing.expect(launcher.installing.?.flow.phase == .done);
    try testing.expect(launcher.canPlay());
}

test "an install stops waiting when the player says so, or when a disc is wrong" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{});
    const launcher = &fixture.launcher;
    try waitForEngine(fixture, &network);
    try launcher.begin();
    try launcher.pickDisc(0, try fixture.path("disc 1"));
    try launcher.pickDisc(1, try fixture.path("disc 2"));
    try launcher.install();
    launcher.stopWaiting();
    try fixture.settle();
    try testing.expectEqual(.now, try launcher.installStart());
    try testing.expectEqual(null, launcher.installing);

    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "song", .data = "a song" });
    try launcher.pickDisc(1, try fixture.path("song"));
    // It is still being read.
    try launcher.install();
    try testing.expect(launcher.install_waits);
    try fixture.settle();
    try testing.expect(!launcher.install_waits and launcher.discs.isWrong(1));
    try testing.expectEqual(.never, try launcher.installStart());
    try testing.expectEqual(null, launcher.installation());
}

test "an install goes on waiting when the engine can't be downloaded, until the player gives one" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    _ = try network.publish(.{ .version = "1.0.2" });
    const launcher = &fixture.launcher;
    try waitForEngine(fixture, &network);
    try launcher.begin();
    try launcher.pickDisc(0, try fixture.path("disc 1"));
    try launcher.pickDisc(1, try fixture.path("disc 2"));
    try launcher.install();
    try fixture.settle();
    try fixture.expectNotice(.release_too_old);
    // Without an engine nothing can be played, so it has a screen of its own.
    try testing.expect(launcher.notice.?.title != null);
    launcher.dismiss();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.install_waits);
    // Nothing comes any more, so another install isn't accepted.
    try testing.expectEqual(.never, try launcher.installStart());
    try launcher.pickEngine(try fixture.makeArchive("given.zip", .{}));
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.installing.?.flow.phase == .done);
    try testing.expect(launcher.canPlay());
}

test "only what stops the player has a screen of its own" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    // The player is at the question, and answers again.
    try launcher.report(.{ .no_folder = "/games/one" });
    try testing.expectEqual(null, launcher.notice.?.title);
    try launcher.report(.{ .download_failed = error.NoNetwork });
    try testing.expectEqualStrings("Stand-in Engine is missing", launcher.notice.?.title.?);
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    // The game can be played without the update.
    try launcher.report(.{ .download_failed = error.NoNetwork });
    try testing.expectEqual(null, launcher.notice.?.title);

    defer stand_in.script = .{};
    stand_in.script = .{ .outcome = .{ .failed = .{ .why = .full } } };
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    try fixture.settle();
    try testing.expectEqualStrings("Stand-in Game isn't installed", launcher.notice.?.title.?);
    try Io.Dir.cwd().access(testing.io, launcher.notice.?.log.?, .{});
}

test "a look that takes long can be stopped, and changes nothing" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.program.hold();
    try launcher.pickEngine(fixture.program.path);
    try testing.expect(!launcher.isCheckLong());
    launcher.checking.?.since = launcher.checking.?.since.subDuration(.fromSeconds(2));
    try testing.expect(launcher.isCheckLong());
    launcher.cancelCheck();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(null, launcher.engine());
}

/// Gives the disc whose text is `text` to add to the installation shown.
fn giveAdded(fixture: *Fixture, index: usize, text: []const u8) !void {
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "added.img", .data = text });
    try fixture.launcher.pickAddedDisc(index, try fixture.path("added.img"));
    try fixture.settle();
}

/// Picks a game that lacks what disc 2 holds, and the engine.
fn pickPartial(fixture: *Fixture) !void {
    _ = try fixture.makeGame("game");
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/" ++ stand_in.lacks_disc_2, .data = "" });
    try fixture.pickBoth("game");
}

test "disc 2 is added later to a game installed without it, which can be played meanwhile" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try pickPartial(fixture);
    // The launcher works it out from the folder of an adopted game, then again at each start.
    try fixture.expectState(.partial);
    try fixture.restart();
    try fixture.expectState(.partial);
    try testing.expect(launcher.canPlay());

    try testing.expect(!try launcher.canComplete());
    try giveAdded(fixture, 1, "disc 2");
    try testing.expect(try launcher.canComplete());
    try launcher.complete();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(launcher.installing.?.flow.phase == .done);
    try fixture.expectState(.ready);
    // It is still not the launcher's to delete.
    try testing.expect(launcher.installation().?.made == null);
    try testing.expect(launcher.completion.discs.status(1) == .empty);
    try fixture.restart();
    try fixture.expectState(.ready);
    // Giving a disc again repairs the game.
    try testing.expect(launcher.allowsCompletion());
}

test "the text is changed for a translation, and back with disc 1" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{.tell_request} };
    try fixture.pickBoth("game");
    launcher.completion.text = .translation;
    try testing.expect(!try launcher.canComplete());
    try launcher.completion.giveTranslation("/texts/es");
    try launcher.complete();
    try fixture.settle();
    try testing.expect(std.mem.endsWith(u8, launcher.installing.?.flow.lines.items[0], "/texts/es"));
    try testing.expect(launcher.completion.text == .keep);

    launcher.completion.text = .original;
    try testing.expect(!try launcher.canComplete());
    try giveAdded(fixture, 0, "disc 1");
    try launcher.complete();
    try fixture.settle();
    try testing.expectEqualStrings("0 First release, original text", launcher.installing.?.flow.lines.items[0]);
}

test "a completion that stops leaves the installation as it was, without a mark" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    const dir = fixture.program.tmp.dir;
    try pickPartial(fixture);

    stand_in.script = .{ .acts = &.{ .{ .whole = 1 }, .{ .say = "  CD2" }, .stay } };
    try giveAdded(fixture, 1, "disc 2");
    try launcher.complete();
    try waitInstall(fixture);
    try testing.expectEqual(.complete, launcher.unfinished().?);
    try testing.expect(!launcher.canPlay() and !launcher.canPick());
    try testing.expect(!try isMarked(fixture));
    launcher.cancelInstall();
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .canceled);
    try fixture.expectState(.partial);
    try testing.expect(launcher.canPlay());
    // It is given again, not resumed as an install is.
    try testing.expect(!launcher.canResume(launcher.installing.?.id));
    try testing.expectEqual(0, launcher.installation().?.whole.len);

    stand_in.script = .{ .outcome = .{ .failed = .{ .why = .full, .said = "NoSpaceLeft" } } };
    // What was given stays, to try again.
    try launcher.complete();
    try fixture.settle();
    try fixture.expectNotice(.completion_failed);
    try testing.expectEqualStrings("NoSpaceLeft", launcher.notice.?.said.?);
    try fixture.expectState(.partial);
    try testing.expect(launcher.canPlay() and !try isMarked(fixture));

    // The game went away since.
    try dir.deleteFile(testing.io, "game/game.dat");
    try launcher.complete();
    try fixture.settle();
    try fixture.expectNotice(.no_folder_to_add);
}

test "what a completion left when the launcher was stopped is deleted at the next start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    const arena = fixture.program.arena();
    const dir = fixture.program.tmp.dir;
    stand_in.script = .{ .acts = &.{ .{ .make_folder = "launcher.partial" }, .{ .say = "  CD2" }, .stay } };
    try pickPartial(fixture);
    try giveAdded(fixture, 1, "disc 2");
    try launcher.complete();
    try waitInstall(fixture);
    // The settings' file has it before it is made, for a launcher that is killed now.
    var kept: Settings = try .load(testing.allocator, testing.io, .{ .path = try fixture.path("data") });
    defer kept.deinit();
    const left = try leftovers.all(&kept, arena);
    try testing.expectEqual(1, left.len);
    try testing.expectEqualStrings("launcher.partial", std.fs.path.basename(left[0].folder));

    try dir.createDirPath(testing.io, "game/launcher.partial/unfinished/discs");
    fixture.close();
    // As the killed one would have left them.
    try kept.save(testing.io);
    try fixture.open();
    try launcher.begin();
    try fixture.settle();
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "game/launcher.partial", .{}));
    try dir.access(testing.io, "game/game.dat", .{});
    try testing.expectEqual(0, (try leftovers.all(launcher.settings, arena)).len);
    try fixture.expectState(.partial);
}

test "the settings forget the folder of a completion once it is gone, and keep one that is left" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    const make: stand_in.Script.Act = .{ .make_folder = "launcher.partial" };
    try pickPartial(fixture);
    for ([_][]const stand_in.Script.Act{ &.{make}, &.{ make, .{ .leave_folder = "launcher.partial" } } }, 0..) |acts, left| {
        stand_in.script = .{ .acts = acts };
        try giveAdded(fixture, 1, "disc 2");
        try launcher.complete();
        try fixture.settle();
        try testing.expect(launcher.installing.?.flow.phase == .done);
        try testing.expectEqual(left, (try leftovers.all(launcher.settings, fixture.program.arena())).len);
    }
    try fixture.expectNotice(.copy_left);
}

test "a disc in a drive is added when the installation lacks it, or when its text is wanted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    const launcher = &fixture.launcher;
    launcher.drives.mounted = fake.mounted();
    try pickPartial(fixture);
    try fake.insert("d", "disc 1");
    try fake.insert("e", "disc 2");
    launcher.adding = true;
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.completion.discs.pathOf(1) != null) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    try testing.expectEqual(null, launcher.completion.discs.pathOf(0));
    try testing.expectEqual(null, launcher.discs.pathOf(1));
    try testing.expect(try launcher.canComplete());
    try launcher.setText(.original);
    try testing.expect(launcher.completion.discs.pathOf(0) != null);
    try launcher.setText(.keep);
    try testing.expectEqual(null, launcher.completion.discs.pathOf(0));
    try launcher.complete();
    while (launcher.installing == null) {
        try launcher.update();
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    // Nothing reads the drives while the installer does.
    try testing.expect(launcher.drives.isStopped());
    launcher.adding = false;
    try fixture.settle();
    try fixture.expectState(.ready);
}

test "an installation is completed with its own engine, not the one chosen last" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var other: stand_in.Program = try .create("engine");
    defer other.destroy();
    try other.reply("version", .{ .stdout = "engine 1.2.0\n" });
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{.tell_engine} };
    try pickPartial(fixture);
    const first = try fixture.program.arena().dupe(u8, launcher.installation().?.id);
    try launcher.pickFolder(try fixture.makeGame("other"));
    try fixture.settle();
    try launcher.pickEngine(other.path);
    try fixture.settle();
    try testing.expectEqualStrings(other.path, launcher.engine().?.program);
    try launcher.select(first);
    try fixture.settle();
    try giveAdded(fixture, 1, "disc 2");
    try launcher.complete();
    try fixture.settle();
    try testing.expectEqualStrings(fixture.program.path, launcher.installing.?.flow.lines.items[0]);
}

test "an installation that stays on a version is completed with that one" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{.tell_engine} };
    const folder = try fixture.makeGame("game");
    try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/" ++ stand_in.lacks_disc_2, .data = "" });
    try launcher.pickFolder(folder);
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try launcher.stayOn(try .parse("1.1.0"));
    try testing.expectFmt("1.2.0", "{f}", .{launcher.installer().?.version});
    try giveAdded(fixture, 1, "disc 2");
    try launcher.complete();
    try fixture.settle();
    try testing.expect(launcher.installing.?.flow.phase == .done);
    const old = launcher.engines.find(try fixture.idOf("1.1.0")).?;
    try testing.expectEqualStrings(old.program, launcher.installing.?.flow.lines.items[0]);
    try expectPinned(fixture, "1.1.0");
}

test "a game without the movies starts right away too, for the player who wants that" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try pickPartial(fixture);
    try launcher.setPreference(.start_game, .{ .toggle = true });
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    fixture.close();
    try fixture.open();
    try launcher.begin();
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.secondsToStart() != null) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    try testing.expect(launcher.state().? == .partial);
}

test "what was given to add is forgotten when another installation is shown" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try pickPartial(fixture);
    try giveAdded(fixture, 1, "disc 2");
    try launcher.pickFolder(try fixture.makeGame("other"));
    try fixture.settle();
    try testing.expect(launcher.completion.discs.status(1) == .empty);
    try testing.expect(!try launcher.canComplete());
}

test "a game installed without its translation is ready, and the player is told" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .make_game, .{ .warn = .{ .without_translation = .{ .why = .{ .not_translation = "es.exe" }, .said = "NoText" } } } } };
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    try fixture.settle();
    try fixture.expectState(.ready);
    try testing.expect(!try isMarked(fixture));
    try fixture.expectNotice(.translation_refused);
    try testing.expectEqualStrings("NoText", launcher.notice.?.said.?);
}

test "the game is started with the options chosen, and those for one start are forgotten" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    const id = try fixture.program.arena().dupe(u8, launcher.installation().?.id);
    try launcher.setLaunchOption(&stand_in.quick, .{ .toggle = true });
    try launcher.setLaunchOption(&stand_in.more, .{ .text = "C:\\My \"Mods\"\\" });
    try launcher.setLaunchOption(&stand_in.level, .{ .text = "3" });
    // Refused, so the last one stays.
    try launcher.setLaunchOption(&stand_in.level, .{ .text = "none" });
    try testing.expectEqual(null, launcher.notice);
    const folder = try fixture.path("game");
    try fixture.program.hold();
    try launcher.play();
    try testing.expectEqual(.started, try fixture.waitTurn());
    const first = try std.fmt.allocPrint(fixture.program.arena(), "--play\n{s}\nquick\nyes\nmore\nC:\\My \"Mods\"\\\nlevel\n3\n", .{folder});
    try testing.expectEqualStrings(first, try fixture.program.arguments());
    try testing.expectEqual(2, launcher.installation().?.options.len);
    try fixture.program.release();
    try fixture.settle();

    // Set again, and lost with the launcher, which keeps the others.
    try launcher.setLaunchOption(&stand_in.level, .{ .text = "4" });
    try fixture.restart();
    try testing.expectEqual(2, launcher.installation().?.options.len);
    // Another installation has its own.
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expectEqual(0, launcher.installation().?.options.len);
    try launcher.select(id);
    try testing.expectEqual(2, launcher.installation().?.options.len);
    // A copy starts as its original does.
    try launcher.setLaunchOption(&stand_in.level, .{ .text = "5" });
    try launcher.duplicate(fixture.program.folder);
    try fixture.settle();
    try testing.expectEqualStrings(try fixture.path("game 2"), launcher.installation().?.folder);
    try testing.expectEqual(2, launcher.installation().?.options.len);
}

test "a mod named for one start that isn't in the game's folder is known before the start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    const files = fixture.program.tmp.dir;
    try fixture.pickBoth("game");
    try files.createDirPath(testing.io, "game/mods/one");
    // No screen has read the mods yet.
    try testing.expectEqual(null, launcher.mods());
    try launcher.setLaunchOption(&stand_in.only, .{ .text = "ONE, two, C:\\Mods\\three, ./four, five.pak" });
    try fixture.settle();
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "two", "five.pak" }), try launcher.missingMods(arena));
    // It doesn't hold the game back.
    try testing.expect(launcher.canPlay());
    // Without any mod, none is missing.
    try launcher.setLaunchOption(&stand_in.bare, .{ .toggle = true });
    try testing.expectEqual(0, (try launcher.missingMods(arena)).len);
    try launcher.setLaunchOption(&stand_in.bare, .{ .toggle = false });
    try testing.expectEqual(2, (try launcher.missingMods(arena)).len);

    // Another installation names none, and the first still does.
    const id = try arena.dupe(u8, launcher.installation().?.id);
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try testing.expectEqual(0, (try launcher.missingMods(arena)).len);
    try files.createDirPath(testing.io, "game/mods/two");
    try launcher.select(id);
    try fixture.settle();
    try testing.expectEqualDeep(@as([]const []const u8, &.{"five.pak"}), try launcher.missingMods(arena));
    try launcher.setLaunchOption(&stand_in.only, .{ .text = "" });
    try testing.expectEqual(0, (try launcher.missingMods(arena)).len);
}

test "the game that starts right away gets the options kept for every start" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try launcher.setPreference(.start_game, .{ .toggle = true });
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try launcher.setLaunchOption(&stand_in.quick, .{ .toggle = true });
    try launcher.setLaunchOption(&stand_in.level, .{ .text = "3" });
    fixture.close();
    try fixture.open();
    try launcher.begin();
    for (0..2000) |_| {
        try launcher.update();
        if (launcher.secondsToStart() != null) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    // Left by the question for its version, which the launcher asks again after the game.
    try fixture.program.tmp.dir.deleteFile(testing.io, "arguments.txt");
    try fixture.program.hold();
    try launcher.startNow();
    const given = try std.fmt.allocPrint(fixture.program.arena(), "--play\n{s}\nquick\nyes\n", .{try fixture.path("game")});
    try testing.expectEqualStrings(given, try fixture.program.arguments());
    try fixture.program.release();
    try fixture.settle();
}

test "an option for one start stays when the game can't be started" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    try fixture.pickBoth("game");
    try launcher.setLaunchOption(&stand_in.level, .{ .text = "3" });
    try fixture.program.tmp.dir.deleteFile(testing.io, std.fs.path.basename(fixture.program.path));
    try launcher.play();
    try fixture.settle();
    try fixture.expectNotice(.game_unstartable);
    try testing.expectEqual(1, launcher.installation().?.options.len);
}

test "the engine lists something for the game shown, and its program stays until it is done" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const launcher = &fixture.launcher;
    const what = &stand_in.game.listings[0];
    try launcher.startListing(what);
    try testing.expectEqual(null, launcher.listing);
    try fixture.pickBoth("game");
    try fixture.program.reply("play", .{ .stdout = "one\ntwo\n" });
    try fixture.program.hold();
    try launcher.startListing(what);
    const given = try std.fmt.allocPrint(fixture.program.arena(), "list\n{s}\n", .{try fixture.path("game")});
    try testing.expectEqualStrings(given, try fixture.program.arguments());
    try testing.expect(!launcher.canPick() and !launcher.canPlay());
    try fixture.program.release();
    try fixture.settle();
    try testing.expectEqualStrings("one\ntwo", launcher.listing.?.answer.?.text);
    try testing.expect(launcher.canPlay());

    // Closed while it runs, it stops.
    try fixture.program.hold();
    try launcher.startListing(what);
    launcher.closeListing();
    try fixture.settle();
    try testing.expectEqual(null, launcher.listing);
    try testing.expect(launcher.canPlay());
}

/// Puts a repository on `network`, at the address of the stand-in game's own, and an archive for each
/// mod of `offered`.
fn putMods(fixture: *Fixture, network: *StandInNetwork, offered: []const struct { id: []const u8, version: []const u8, engine: []const u8 = "1.0" }) !void {
    const arena = fixture.program.arena();
    var out: std.ArrayList(u8) = .empty;
    for (offered) |mod| {
        const url = try std.fmt.allocPrint(arena, "https://mods.example.test/{s}.pak", .{mod.id});
        const bytes = try hog.build(arena, &.{
            .{ .name = "mod.ini", .data = try std.fmt.allocPrint(arena, "[Mod]\r\nVersion={s}\r\n", .{mod.version}) },
            .{ .name = "a.shp", .data = mod.id },
        });
        try network.put(url, .{ .bytes = bytes });
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        try out.print(arena, "{s}{{\"id\":\"{s}\",\"version\":\"{s}\",\"openreliant\":\"{s}\",\"size\":{d},\"archive\":\"{s}\",\"sha256\":\"{x}\"}}", .{ if (out.items.len > 0) "," else "", mod.id, mod.version, mod.engine, bytes.len, url, &digest });
    }
    try network.put(stand_in.mods.repositories.?.default.url, .{ .bytes = try std.fmt.allocPrint(arena, "{{\"mods\":[{s}]}}", .{out.items}) });
}

test "a mod of the catalogue is installed and recorded, then updated" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try prepareMods(fixture);
    launcher.network = network.network();
    try putMods(fixture, &network, &.{ .{ .id = "viper", .version = "1.0" }, .{ .id = "one", .version = "9.0" }, .{ .id = "coyote", .version = "1.0" }, .{ .id = "late", .version = "1.0", .engine = "1.2" } });
    try launcher.openCatalogue();
    try fixture.settle();
    const found = launcher.catalogue.found().?;
    try testing.expectEqual(4, found.entries.len);
    try testing.expectEqual(.by_hand, std.meta.activeTag(launcher.actionOf(&found.entries[found.find("one").?]).?));
    try testing.expectEqual(.engine_too_old, std.meta.activeTag(launcher.actionOf(&found.entries[found.find("late").?]).?));
    try launcher.mods().?.toggle("two");

    try launcher.getMod("viper");
    try testing.expectEqual(.mod, launcher.unfinished().?);
    try testing.expect(!launcher.canPlay());
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try expectMods(fixture, "one -two two.pak viper.pak");
    try testing.expect(launcher.mods().?.hasChanges());
    const list = launcher.mods().?;
    for (list.items, list.statuses) |item, status| if (std.mem.eql(u8, item.name, "viper.pak")) try testing.expectEqual(.loads, std.meta.activeTag(status));
    try expectSettings(fixture, "[Mods]\r\none=1\r\ntwo=1\r\nTWO.pak=1\r\ntwo.pak=0\r\ngone=0\r\n[Sound]\r\nMusic=3\r\n[Downloaded]\r\ntwo.pak=there\r\nother.pak=there\r\nviper.pak=official\r\n");
    try files.access(testing.io, "game/mods/viper.pak.sum", .{});
    try testing.expectEqual(.none, std.meta.activeTag(launcher.actionOf(&found.entries[found.find("viper").?]).?));
    // One that needs a newer engine isn't installed, however it is asked for.
    try launcher.getMod("late");
    try testing.expectEqual(null, launcher.changing_mods);
    try launcher.getMod("coyote");
    try fixture.settle();

    // Both have a newer version, and one can't be downloaded any more.
    try putMods(fixture, &network, &.{ .{ .id = "viper", .version = "1.1" }, .{ .id = "coyote", .version = "1.1" }, .{ .id = "one", .version = "9.0" } });
    try network.put("https://mods.example.test/coyote.pak", .{ .fails = error.NoNetwork });
    try launcher.readCatalogue();
    try fixture.settle();
    try testing.expectEqual(2, launcher.countUpdates());
    try launcher.updateMods();
    try fixture.settle();
    try fixture.expectNotice(.mod_not_fetched);
    try testing.expectEqual(1, launcher.countUpdates());
    try testing.expectEqual(0, launcher.mods_due.items.len);
    try files.access(testing.io, "game/mods/coyote.pak", .{});
    try files.access(testing.io, "game/mods/one", .{});
    try putMods(fixture, &network, &.{.{ .id = "coyote", .version = "1.1" }});
    try launcher.readCatalogue();
    try fixture.settle();
    try launcher.updateMods();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(0, launcher.countUpdates());
}

test "a mod that is downloaded can be stopped, with those that follow" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try prepareMods(fixture);
    launcher.network = network.network();
    try putMods(fixture, &network, &.{ .{ .id = "viper", .version = "1.0" }, .{ .id = "coyote", .version = "1.0" } });
    try launcher.openCatalogue();
    try fixture.settle();
    try network.put("https://mods.example.test/viper.pak", .{ .stays = "x" });
    try launcher.addDue("viper");
    try launcher.addDue("coyote");
    try launcher.getNext();
    try network.waiting.wait(testing.io);
    launcher.cancelMod();
    try testing.expectEqual(null, launcher.unfinished());
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try expectMods(fixture, "one two two.pak");
    try testing.expectError(error.FileNotFound, fixture.program.tmp.dir.access(testing.io, "game/mods/.launcher", .{}));

    // Nor while the game runs.
    try fixture.program.hold();
    try launcher.play();
    _ = try fixture.waitTurn();
    try launcher.getMod("coyote");
    try testing.expectEqual(null, launcher.changing_mods);
    try fixture.program.release();
    try fixture.settle();
}

test "a mod isn't updated from another repository while its own can't be read" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try prepareMods(fixture);
    launcher.network = network.network();
    const official = stand_in.mods.repositories.?.default.url;
    // The first that has the mod installs it, and the other has a later one.
    try putMods(fixture, &network, &.{.{ .id = "viper", .version = "1.0" }});
    try launcher.openCatalogue();
    try fixture.settle();
    try launcher.getMod("viper");
    try fixture.settle();
    try putMods(fixture, &network, &.{.{ .id = "viper", .version = "2.0" }});
    try network.put("https://other.test/", network.answers.get(official).?);
    try network.put(official, .{ .fails = error.NoNetwork });
    try launcher.setRepositories(.{ .add = .{ .name = "other", .url = "https://other.test/" } });
    try launcher.readCatalogue();
    try fixture.settle();
    const found = launcher.catalogue.found().?;
    try testing.expectEqual(1, found.failed.len);
    const entry = &found.entries[found.find("viper").?];
    try testing.expectEqualStrings("official", launcher.actionOf(entry).?.repository_unread);
    try testing.expectEqual(0, launcher.countUpdates());
    try launcher.getMod("viper");
    try testing.expectEqual(null, launcher.changing_mods);
    // Off the list, it counts no more.
    try launcher.setRepositories(.{ .remove = "official" });
    try launcher.readCatalogue();
    try fixture.settle();
    try testing.expectEqual(1, launcher.countUpdates());
    try launcher.updateMods();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqualStrings("other", launcher.game_settings.?.document.get("Downloaded", "viper.pak").?);
}

test "an archive of the player's own is replaced from the catalogue only when they say so" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    try prepareMods(fixture);
    launcher.network = network.network();
    const own = try hog.build(fixture.program.arena(), &.{.{ .name = "mod.ini", .data = "[Mod]\r\nVersion=1.0\r\n" }});
    try files.writeFile(testing.io, .{ .sub_path = "game/mods/viper.pak", .data = own });
    try launcher.readMods();
    try fixture.settle();
    try putMods(fixture, &network, &.{ .{ .id = "viper", .version = "1.1" }, .{ .id = "coyote", .version = "1.0" } });
    try launcher.openCatalogue();
    try fixture.settle();
    try launcher.getMod("coyote");
    try fixture.settle();
    try putMods(fixture, &network, &.{ .{ .id = "viper", .version = "1.1" }, .{ .id = "coyote", .version = "1.1" } });
    try launcher.readCatalogue();
    try fixture.settle();
    try testing.expectEqual(1, launcher.countUpdates());
    try launcher.updateMods();
    try fixture.settle();
    try fixture.expectNotice(.mods_left_out);
    try testing.expect(std.mem.find(u8, launcher.notice.?.text, "viper.pak") != null);
    try testing.expectEqual(0, launcher.countUpdates());
    try testing.expectEqualStrings(own, try files.readFileAlloc(testing.io, "game/mods/viper.pak", fixture.program.arena(), .unlimited));

    for ([_]bool{ false, true }) |replace| {
        try launcher.getMod("viper");
        try waitAsking(fixture);
        try testing.expectEqualStrings("viper.pak", launcher.changing_mods.?.asking.?);
        launcher.answerMod(replace);
        try fixture.settle();
        const same = std.mem.eql(u8, own, try files.readFileAlloc(testing.io, "game/mods/viper.pak", fixture.program.arena(), .unlimited));
        try testing.expectEqual(replace, !same);
    }
}

test "a start puts right the mods that a launcher that was stopped was replacing" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const files = fixture.program.tmp.dir;
    try prepareMods(fixture);
    const corner = "game/mods/.launcher/";
    try files.createDirPath(testing.io, corner ++ "new");
    try files.createDirPath(testing.io, corner ++ "old");
    try files.rename("game/mods/two.pak", files, corner ++ "old/two.pak", testing.io);
    try files.writeFile(testing.io, .{ .sub_path = corner ++ "new/two.pak", .data = "half of it" });
    // The game that still runs may use them.
    fixture.launcher.left_running = .{};
    try fixture.launcher.startSurvey();
    try fixture.settle();
    try files.access(testing.io, corner ++ "old/two.pak", .{});
    // The mods are read while the launcher looks, or before.
    try fixture.restart();
    try fixture.launcher.readMods();
    try fixture.settle();
    try files.access(testing.io, "game/mods/two.pak", .{});
    try testing.expectError(error.FileNotFound, files.access(testing.io, corner, .{}));
    try expectMods(fixture, "one two two.pak");

    // One that got its name, of which the settings don't say where it comes from.
    try files.createDirPath(testing.io, corner ++ "new");
    try files.writeFile(testing.io, .{ .sub_path = corner ++ "origin.txt", .data = "two.pak\nofficial\ntwo.pak\n" });
    try fixture.restart();
    try fixture.settle();
    try testing.expectEqualStrings("official", fixture.launcher.game_settings.?.document.get("Downloaded", "two.pak").?);
    try testing.expectError(error.FileNotFound, files.access(testing.io, corner, .{}));
}

test "the catalogue is read by itself only when the player looks at their mods, and lets the launcher ask" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const address = stand_in.mods.repositories.?.default.url;
    try prepareMods(fixture);
    try putMods(fixture, &network, &.{.{ .id = "two", .version = "2.0" }});
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try fixture.restartOn(&network);
    try launcher.readMods();
    try fixture.settle();
    try testing.expectEqual(0, network.asked.items.len);
    // Opening the catalogue asks for it, once.
    try launcher.openCatalogue();
    try fixture.settle();
    try launcher.openCatalogue();
    try fixture.settle();
    try testing.expectEqual(1, network.asked.items.len);
    try testing.expectEqualStrings(address, network.asked.items[0]);

    // On, the home screen alone asks for the engine and the launcher, and the mods for the catalogue.
    try launcher.setPreference(.check_updates, .{ .toggle = true });
    try fixture.restartOn(&network);
    var before = network.asked.items.len;
    try testing.expectEqual(3, before);
    for (0..2) |_| {
        try launcher.readMods();
        try fixture.settle();
    }
    try testing.expectEqual(before + 1, network.asked.items.len);
    // A repository that fails isn't tried again by itself.
    try network.put(address, .{ .fails = error.NoNetwork });
    try fixture.restartOn(&network);
    before = network.asked.items.len;
    for (0..2) |_| {
        try launcher.readMods();
        try fixture.settle();
    }
    try testing.expectEqual(before + 1, network.asked.items.len);
    try testing.expectEqual(1, launcher.catalogue.found().?.failed.len);
    try testing.expectEqual(null, launcher.notice);
    // An empty list is no catalogue.
    try stand_in.replaceFile(fixture.program.tmp.dir, "game/game.ini", "[Repositories]\r\n");
    try launcher.readMods();
    try fixture.settle();
    try testing.expect(!launcher.catalogue.exists());
    try testing.expectEqual(before + 1, network.asked.items.len);
}

test "the player chooses which repositories are read, and in which order" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const files = fixture.program.tmp.dir;
    const official = stand_in.mods.repositories.?.default;
    const mine: catalogues.Repository = .{ .name = "mine", .url = "https://mine.test/mods.json" };
    try prepareMods(fixture);
    try stand_in.replaceFile(files, "game/game.ini", "[Sound]\r\nMusic=3\r\n");
    // Its list has the same mod as the official one, and another.
    try putMods(fixture, &network, &.{ .{ .id = "viper", .version = "2.0" }, .{ .id = "coyote", .version = "1.0" } });
    try network.put(mine.url, .{ .bytes = try fixture.program.arena().dupe(u8, network.answers.get(official.url).?.bytes) });
    try putMods(fixture, &network, &.{.{ .id = "viper", .version = "1.0" }});
    try launcher.setPreference(.check_updates, .{ .toggle = false });
    try fixture.restartOn(&network);
    try launcher.readMods();
    try fixture.settle();

    try launcher.setRepositories(.{ .add = mine });
    try expectSettings(fixture, "[Sound]\r\nMusic=3\r\n[Repositories]\r\nofficial=https://mods.example.test/mods.json\r\nmine=https://mine.test/mods.json\r\n");
    try testing.expectEqual(2, launcher.catalogue.repositories.len);
    try fixture.settle();
    // Nothing is asked until the player opens the catalogue.
    try testing.expectEqual(0, network.asked.items.len);
    try launcher.openCatalogue();
    try fixture.settle();
    var found = launcher.catalogue.found().?;
    try testing.expectEqual(2, found.entries.len);
    try testing.expectEqualStrings("official", found.entries[found.find("viper").?].repository);

    try launcher.setRepositories(.{ .move = .{ .name = "mine", .to = "official" } });
    try testing.expectEqual(null, launcher.catalogue.found());
    // One that can't be read leaves the others.
    try network.put(official.url, .{ .fails = error.NotFound });
    try launcher.openCatalogue();
    try fixture.settle();
    found = launcher.catalogue.found().?;
    try testing.expectEqualStrings("mine", found.entries[found.find("viper").?].repository);
    try testing.expectEqualStrings("2.0", found.entries[found.find("viper").?].version.?);
    try testing.expectEqual(1, found.failed.len);
    try testing.expectEqualStrings("official", found.failed[0].repository.name);

    // What was written there since stays.
    try files.writeFile(testing.io, .{ .sub_path = "game/game.ini", .data = "[Repositories]\r\nmine=https://mine.test/mods.json\r\n[Sound]\r\nMusic=4\r\n" });
    try launcher.setRepositories(.{ .remove = "mine" });
    try expectSettings(fixture, "[Repositories]\r\n[Sound]\r\nMusic=4\r\n");
    try testing.expect(!launcher.catalogue.exists());
    try launcher.setRepositories(.add_official);
    try expectSettings(fixture, "[Repositories]\r\nofficial=https://mods.example.test/mods.json\r\n[Sound]\r\nMusic=4\r\n");
    try testing.expect(launcher.catalogue.exists());

    // The game writes the whole file as it ends.
    try fixture.program.hold();
    try launcher.play();
    _ = try fixture.waitTurn();
    try testing.expect(!launcher.canSetRepositories());
    try launcher.setRepositories(.{ .add = mine });
    try testing.expectEqual(1, launcher.catalogue.repositories.len);
    try fixture.program.release();
    try fixture.settle();
    try testing.expect(launcher.canSetRepositories());
}

test "a mod that needs a newer engine says what can be done about it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const needed: engines.Version = try .parse("1.2.0");
    try fixture.pickBoth("game");
    try testing.expectEqual(Launcher.Remedy.manage, launcher.remedyFor(needed));
    fixture.close();
    try fixture.program.tmp.dir.deleteTree(testing.io, "data");
    try fixture.open();
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{"1.1.0"});
    try testing.expectEqual(Launcher.Remedy.wait, launcher.remedyFor(needed));
    _ = try network.publish(.{ .version = "1.2.0" });
    launcher.news.answered = null;
    try testing.expectEqual(Launcher.Remedy.look, launcher.remedyFor(needed));
    try launcher.lookForUpdates();
    try fixture.settle();
    try testing.expectEqual(Launcher.Remedy.update, launcher.remedyFor(needed));
    try testing.expectEqual(Launcher.Remedy.wait, launcher.remedyFor(try .parse("1.3.0")));

    // An update doesn't reach an installation that stays on its version.
    try launcher.stayOn(try .parse("1.1.0"));
    try testing.expectEqual(Launcher.Remedy.follow, launcher.remedyFor(needed));
    try launcher.updateEngine();
    try fixture.settle();
    try testing.expectEqual(Launcher.Remedy.follow, launcher.remedyFor(needed));
    try testing.expectEqual(Launcher.Remedy.wait, launcher.remedyFor(try .parse("1.3.0")));
    try launcher.manageEngine();
    try fixture.settle();
    try fixture.expectEngine("1.2.0");
}

/// Checks that the installation shown stays on `version`, which plays it.
fn expectPinned(fixture: *Fixture, version: []const u8) !void {
    try testing.expectFmt(version, "{f}", .{(fixture.launcher.installation().?.pinned orelse return error.TestExpectedPin)});
    try fixture.expectEngine(version);
}

test "an installation stays on its version, while the others are updated and go back" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{"1.1.0"});
    const first = try arena.dupe(u8, launcher.installation().?.id);
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try launcher.stayOn(try .parse("1.1.0"));
    try expectPinned(fixture, "1.1.0");
    // It is for that one alone.
    try launcher.pickFolder(try fixture.makeGame("second"));
    try fixture.settle();
    const second = try arena.dupe(u8, launcher.installation().?.id);
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try launcher.select(first);
    try launcher.settings.save(testing.io);

    // The update is asked for on the screen of the one that stays, or comes by itself.
    for ([_][]const u8{ "1.2.0", "1.3.0" }) |version| {
        _ = try network.publish(.{ .version = version });
        if (std.mem.eql(u8, version, "1.3.0")) {
            try launcher.settings.file.set("Launcher", Preferences.key.automatic_updates, "yes");
            try launcher.settings.save(testing.io);
            try fixture.restartOn(&network);
        } else {
            try fixture.restartOn(&network);
            try fixture.expectOffer(version, .update);
            try testing.expectFmt("1.1.0", "{f}", .{launcher.offer().?.current});
            try launcher.updateEngine();
            try testing.expect(launcher.getting != null);
        }
        try fixture.settle();
        try testing.expectEqual(null, launcher.notice);
        if (!std.mem.eql(u8, launcher.installation().?.id, first)) try launcher.select(first);
        try expectPinned(fixture, "1.1.0");
        try testing.expect(launcher.canPlay());
        try testing.expectFmt(version, "{f}", .{launcher.engineOf(launcher.library.find(second)).?.version});
        try testing.expectEqual(null, launcher.offer());
    }
    // Two older versions are more than the player keeps, but one plays an installation.
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0", "1.3.0" });
    try testing.expectFmt("1.1.0", "{f}", .{launcher.sheet().?.version.?});

    try testing.expectFmt("1.2.0", "{f}", .{launcher.versionBefore().?.version});
    try launcher.goBack();
    try expectPinned(fixture, "1.1.0");
    try testing.expectFmt("1.2.0", "{f}", .{launcher.engineOf(launcher.library.find(second)).?.version});
    // The versions screen changes the version of the others too.
    try testing.expect(launcher.canUse(launcher.engines.find(try fixture.idOf("1.3.0")).?));
    try launcher.useVersion(try fixture.idOf("1.3.0"));
    try expectPinned(fixture, "1.1.0");
    try testing.expectFmt("1.3.0", "{f}", .{launcher.engineOf(launcher.library.find(second)).?.version});
    try testing.expect(!launcher.canUse(launcher.engines.find(try fixture.idOf("1.3.0")).?));

    // It is told apart from going back: following again is the installation's own.
    try fixture.restart();
    try expectPinned(fixture, "1.1.0");
    try launcher.manageEngine();
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try fixture.expectEngine("1.3.0");
    try testing.expectFmt("1.3.0", "{f}", .{launcher.sheet().?.version.?});
}

test "a new installation follows updates when the one shown stays on its version" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try launcher.stayOn(try .parse("1.1.0"));
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(2, launcher.library.items.items.len);
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try fixture.expectEngine("1.2.0");
}

test "a version that an installation stays on is removed only once confirmed, and can be had again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try launcher.stayOn(try .parse("1.1.0"));
    const old = try arena.dupe(u8, try fixture.idOf("1.1.0"));
    try testing.expect(launcher.isInUse(old) and !launcher.isFollowed(old));
    try testing.expectEqual(1, (try launcher.stayingOn(arena, old)).len);
    try testing.expect(!launcher.isFollowed(try fixture.idOf("1.2.0")));
    try launcher.removeEngine(old, false);
    try testing.expectEqual(null, launcher.removing);
    try launcher.removeEngine(old, true);
    try fixture.settle();
    try fixture.expectManaged(&.{"1.2.0"});

    // Neither another version nor a download takes its place by itself.
    try fixture.restartOn(&network);
    try testing.expectEqual(null, launcher.engine());
    try fixture.expectState(.no_version);
    try testing.expect(!launcher.canPlay());
    try testing.expectFmt("1.1.0", "{f}", .{launcher.state().?.no_version});
    try testing.expectEqual(null, launcher.notice);

    try testing.expect(launcher.canDownload());
    try launcher.download();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try expectPinned(fixture, "1.1.0");
    try testing.expect(launcher.canPlay());
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0" });
    try testing.expectFmt("1.2.0", "{f}", .{launcher.engines.inUse(&stand_in.engine).?.version});

    // Its files went away behind the launcher's back.
    try Io.Dir.cwd().deleteTree(testing.io, std.fs.path.dirname(launcher.engine().?.program).?);
    try fixture.restartOn(&network);
    try fixture.expectState(.no_version);
    try launcher.download();
    try fixture.settle();
    try testing.expect(launcher.canPlay());
    try expectPinned(fixture, "1.1.0");

    try launcher.removeEngine(try fixture.idOf("1.1.0"), true);
    try fixture.settle();
    // The release was taken back: following updates is what is left.
    try network.put(try @import("releases.zig").addressOf(arena, &stand_in.engine, try .parse("1.1.0")), .{ .fails = error.NotFound });
    try launcher.download();
    try fixture.settle();
    try fixture.expectNotice(.release_gone);
    try fixture.expectState(.no_version);
    try launcher.manageEngine();
    try fixture.expectEngine("1.2.0");
    try testing.expect(launcher.canPlay());
}

test "an archive of the version an installation stays on brings it back, and another one ends the stay" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try launcher.stayOn(try .parse("1.1.0"));
    try launcher.removeEngine(try fixture.idOf("1.1.0"), true);
    try fixture.settle();
    try launcher.pickEngine(try fixture.makeArchive("old.zip", .{ .version = "1.1.0" }));
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try expectPinned(fixture, "1.1.0");
    try testing.expectFmt("1.2.0", "{f}", .{launcher.engines.inUse(&stand_in.engine).?.version});

    try launcher.pickEngine(try fixture.makeArchive("new.zip", .{ .version = "1.3.0" }));
    try fixture.settle();
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try fixture.expectEngine("1.3.0");

    // So does the player's own copy.
    try launcher.stayOn(try .parse("1.2.0"));
    try testing.expectEqual(0, (try launcher.otherEngines(fixture.program.arena())).len);
    try launcher.pickEngine(fixture.program.path);
    try fixture.settle();
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try testing.expectEqual(engines.Kind.external, launcher.engine().?.kind);
    try launcher.stayOn(try .parse("1.2.0"));
    try expectPinned(fixture, "1.2.0");
    try testing.expectEqual(null, launcher.installation().?.engine);
    try testing.expectEqual(1, (try launcher.otherEngines(fixture.program.arena())).len);
}

test "a duplicate stays on the version of its original" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try launcher.stayOn(try .parse("1.1.0"));
    try launcher.duplicate(fixture.program.folder);
    try fixture.settle();
    try testing.expectEqual(2, launcher.library.items.items.len);
    try fixture.restart();
    for (launcher.library.items.items) |installed| try testing.expectFmt("1.1.0", "{f}", .{installed.pinned.?});
    // Each then goes its own way.
    try launcher.manageEngine();
    try testing.expectEqual(1, (try launcher.stayingOn(fixture.program.arena(), try fixture.idOf("1.1.0"))).len);
}

test "an install uses the version the player chose, and the installation stays on it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    const versions = try launcher.keptVersions(arena);
    try testing.expectEqual(2, versions.len);
    try testing.expectFmt("1.2.0", "{f}", .{versions[0].version});
    try prepareInstall(fixture, &.{"whole"});
    try launcher.installWith(try .parse("1.1.0"));
    try testing.expectFmt("1.1.0", "{f}", .{launcher.installer().?.version});
    try launcher.install();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try expectPinned(fixture, "1.1.0");
    const log = try Io.Dir.cwd().readFileAlloc(testing.io, launcher.installing.?.flow.log.?, arena, .unlimited);
    try testing.expect(std.mem.find(u8, log, "Stand-in Engine 1.1.0\n") != null);
    // The next install starts without it.
    try testing.expectEqual(null, launcher.install_version);
    try testing.expectFmt("1.2.0", "{f}", .{launcher.installer().?.version});
}

test "an install started again keeps the installation on its version" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    defer stand_in.script = .{};
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try prepareInstall(fixture, &.{"whole"});
    try launcher.installWith(try .parse("1.1.0"));
    stand_in.script = .{ .acts = &.{.make_game}, .outcome = .{ .failed = .{ .why = .full } } };
    try launcher.install();
    try fixture.settle();
    try fixture.expectNotice(.install_failed);
    try expectPinned(fixture, "1.1.0");
    // The choice isn't kept, and the installation is.
    try fixture.restart();
    stand_in.script = .{};
    try testing.expectEqual(null, launcher.install_version);
    try prepareInstall(fixture, &.{"whole"});
    try launcher.pickDestination(launcher.installation().?.folder);
    try fixture.settle();
    try launcher.install();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expectEqual(1, launcher.library.items.items.len);
    try expectPinned(fixture, "1.1.0");
    try fixture.expectState(.ready);
}

test "an update while an install is prepared keeps the version chosen for it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    _ = try network.publish(.{ .version = "1.3.0" });
    try fixture.restartOn(&network);
    try launcher.installWith(try .parse("1.1.0"));
    try launcher.updateEngine();
    try fixture.settle();
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0", "1.3.0" });
    // One that is removed all the same isn't chosen any more.
    try launcher.removeEngine(try fixture.idOf("1.1.0"), false);
    try fixture.settle();
    try testing.expectEqual(null, launcher.install_version);
    try testing.expectFmt("1.3.0", "{f}", .{launcher.installer().?.version});
}

test "an installation stays as it is while its game runs" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    try launcher.pickFolder(try fixture.makeGame("game"));
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    const folder = std.fs.path.dirname(launcher.engine().?.program).?;
    const hold = try std.fs.path.join(fixture.program.arena(), &.{ folder, "hold" });
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = hold, .data = "" });
    try launcher.play();
    try testing.expectEqual(Launcher.Turn.started, try fixture.waitTurn());
    try launcher.stayOn(try .parse("1.1.0"));
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try Io.Dir.cwd().deleteFile(testing.io, hold);
    try fixture.settle();
    // A version that isn't there can't be chosen.
    try launcher.stayOn(try .parse("1.5.0"));
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try launcher.stayOn(try .parse("1.1.0"));
    try expectPinned(fixture, "1.1.0");
}

test "the version an installation stays on is the one that starts and lists, and can't be removed meanwhile" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    const game = try fixture.makeGame("game");
    try launcher.pickFolder(game);
    try fixture.settle();
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try launcher.stayOn(try .parse("1.1.0"));
    try launcher.setLaunchOption(&stand_in.quick, .{ .toggle = true });
    try fixture.settle();
    const id = try arena.dupe(u8, launcher.engine().?.id);
    var folder = try Io.Dir.cwd().openDir(testing.io, std.fs.path.dirname(launcher.engine().?.program).?, .{});
    defer folder.close(testing.io);

    for ([_]enum { lists, plays }{ .lists, .plays }) |what| {
        try folder.writeFile(testing.io, .{ .sub_path = "hold", .data = "" });
        const given = switch (what) {
            .lists => try std.fmt.allocPrint(arena, "list\n{s}\n", .{game}),
            .plays => try std.fmt.allocPrint(arena, "--play\n{s}\nquick\nyes\n", .{game}),
        };
        switch (what) {
            .lists => try launcher.startListing(&stand_in.game.listings[0]),
            .plays => try launcher.play(),
        }
        for (0..2000) |_| {
            const last = folder.readFileAlloc(testing.io, "arguments.txt", arena, .unlimited) catch "";
            if (std.mem.eql(u8, last, given)) break;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        } else return error.TestTimedOut;
        try testing.expect(!launcher.canUse(launcher.engines.find(try fixture.idOf("1.2.0")).?));
        try launcher.removeEngine(id, true);
        try testing.expectEqual(null, launcher.removing);
        try launcher.manageEngine();
        try expectPinned(fixture, "1.1.0");
        try folder.deleteFile(testing.io, "hold");
        try fixture.settle();
    }
    try fixture.expectManaged(&.{ "1.1.0", "1.2.0" });
}

test "a resumed install uses the version its installation stays on, and waits when that one is gone" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    var network: StandInNetwork = .init();
    defer network.deinit();
    const launcher = &fixture.launcher;
    const arena = fixture.program.arena();
    defer stand_in.script = .{};
    try fixture.updateThrough(&network, &.{ "1.1.0", "1.2.0" });
    try prepareInstall(fixture, &.{"whole"});
    try launcher.installWith(try .parse("1.1.0"));
    stand_in.script = .{ .acts = &.{.make_game}, .outcome = .{ .failed = .{ .why = .full } } };
    try launcher.install();
    try fixture.settle();
    try expectPinned(fixture, "1.1.0");
    const id = try arena.dupe(u8, launcher.installation().?.id);

    // It fails again, and is still on its version.
    try fixture.restart();
    try launcher.resumeInstall(id, true);
    try testing.expectFmt("1.1.0", "{f}", .{launcher.installer().?.version});
    try settleResumed(fixture);
    try fixture.expectNotice(.install_failed);
    try expectPinned(fixture, "1.1.0");
    const log = try Io.Dir.cwd().readFileAlloc(testing.io, launcher.installing.?.flow.log.?, arena, .unlimited);
    try testing.expect(std.mem.find(u8, log, "Stand-in Engine 1.1.0\n") != null);

    // Without it, the install doesn't start with another version by itself.
    stand_in.script = .{};
    try launcher.removeEngine(try fixture.idOf("1.1.0"), true);
    try fixture.settle();
    try fixture.restart();
    try launcher.resumeInstall(id, true);
    try settleResumed(fixture);
    try testing.expectEqual(null, launcher.installing);
    try testing.expectEqual(null, launcher.installer());
    try testing.expect(launcher.installation().?.incomplete);

    // The player has it follow updates instead.
    try launcher.installWith(null);
    try fixture.settle();
    try launcher.install();
    try fixture.settle();
    try testing.expectEqual(null, launcher.notice);
    try testing.expect(!launcher.installation().?.incomplete);
    try testing.expectEqual(null, launcher.installation().?.pinned);
    try fixture.expectEngine("1.2.0");
}

test "an install that an earlier launcher left running holds the installations back until it ends" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    defer stand_in.script = .{};
    const launcher = &fixture.launcher;
    stand_in.script = .{ .acts = &.{ .make_game, .{ .say = "  game.dat" }, .stay } };
    try prepareInstall(fixture, &.{"whole"});
    try launcher.install();
    try waitInstall(fixture);
    const data = try Io.Dir.cwd().openDir(testing.io, try fixture.path("data"), .{});
    defer data.close(testing.io);
    // The install holds its file while it runs, and gives it to the programs it starts.
    try testing.expect(held.isHeld(testing.io, data, Entry.installing.name()));
    launcher.cancelInstall();
    try fixture.settle();
    try testing.expect(!held.isHeld(testing.io, data, Entry.installing.name()));
    const id = try fixture.program.arena().dupe(u8, launcher.installation().?.id);
    try testing.expect(launcher.canResume(id));

    // The launcher is killed, and the engine that it started goes on: here the test holds the file.
    const left = try held.take(testing.io, data, Entry.installing.name());
    var holds = true;
    defer if (holds) left.close(testing.io);
    fixture.close();
    try fixture.open();
    try launcher.update();
    try testing.expect(launcher.installLeftRuns());
    try testing.expect(!launcher.canResume(id) and !launcher.canPick() and !launcher.canPlay());
    try launcher.resumeInstall(id, true);
    try testing.expect(launcher.installing == null and launcher.resuming == null and launcher.checking == null);

    // It ends.
    left.close(testing.io);
    holds = false;
    try fixture.settle();
    try testing.expect(!launcher.installLeftRuns() and launcher.canResume(id));
}
