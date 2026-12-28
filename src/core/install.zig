//! An install, as a job. The game's description does the work and tells `Run` what it does: this file
//! sends that to the interface, and keeps the install's log. `flow.zig` makes a course of the events.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const condition = @import("condition.zig");
const Entry = @import("data_folder.zig").Entry;
const contract = @import("game.zig");
const Game = contract.Game;
const holding = @import("held.zig");
const Job = @import("job.zig").Job;
const kept = @import("kept.zig");
const mark = @import("mark.zig");
const stand_in = @import("stand_in.zig");
const strings = @import("strings.zig");

/// What an install tells. What it points at lives as long as the job.
pub const Event = union(enum) {
    /// What the install does, in order: before anything else.
    steps: []const Step,
    /// The step at this place in `steps` has started, and the ones before it are over.
    step: usize,
    /// The step at this place isn't done, since the player went on without the medium it needs.
    passed: usize,
    /// How far the step that runs is.
    progress: Progress,
    /// A line of the installer's log.
    line: []const u8,
    /// The install needs the medium at this place in the game's `media`, and waits for an `Answer`.
    medium: usize,
    /// All that the medium at this place in the game's `media` holds is in the folder.
    whole: usize,
    warning: Warning,
    /// The file that keeps the log.
    log: []const u8,
    /// A question, for the settings to name this folder before it is made (`leftovers.zig`).
    making: []const u8,
    /// This folder, which the job had made, couldn't be removed.
    left: []const u8,
    /// This folder, which the job had made, holds files of the game that couldn't be put back.
    held: []const u8,
    /// The media whose part isn't in the game's folder, once the game is installed or completed.
    missing: contract.MediaSet,
    /// What the game's folder is like, once the game is installed.
    looked: condition.Condition,
    /// The last event, unless the install was cancelled.
    ended: Outcome,
};

pub const Step = struct {
    /// What it does, for the player, such as "Unpack the game".
    label: []const u8,
};

/// In bytes.
pub const Progress = struct { done: u64, total: u64 };

pub const Answer = union(enum) {
    /// The medium is at this path. It must live as long as the job.
    path: []const u8,
    /// Go on without it.
    without,
    /// The settings name the folder.
    noted,
};

/// Something the player should know, which doesn't stop the install.
pub const Warning = union(enum) {
    /// The installation lacks what the medium at this place in the game's `media` holds.
    without_medium: usize,
    /// The game is installed, and the translation isn't, for this reason.
    without_translation: Failure,
};

pub const Outcome = union(enum) { done, failed: Failure };

pub const Failure = struct {
    why: Why,
    /// What the installer said of it, in its own words.
    said: ?[]const u8 = null,

    pub const Why = union(enum) {
        /// The file or folder given isn't there any more: a medium, or the translation.
        gone: []const u8,
        /// The one given for a medium isn't a disc image, or is of another disc.
        not_image: []const u8,
        other_disc: []const u8,
        /// Both files are the medium at this place in the game's `media`.
        twice: usize,
        /// The medium at this place is needed.
        needs: usize,
        unknown_release,
        /// The file at this path isn't a translation, or this one is damaged.
        not_translation: []const u8,
        translation_damaged: []const u8,
        translation_lacks: struct { path: []const u8, file: []const u8 },
        translation_unreadable: struct { path: []const u8, err: anyerror },
        damaged: Damaged,
        lacks: struct { medium: ?usize, file: []const u8 },
        /// The game's folder can't be written.
        unwritable: anyerror,
        /// A file the install reads or writes is open in another program.
        busy,
        full,
        /// The installer can't be started, or followed.
        unstartable: anyerror,
        /// Only what the installer said tells.
        other,
    };

    pub const Damaged = struct {
        /// Null when the installer doesn't tell which.
        medium: ?usize,
        /// The last file that was installed whole.
        after: ?[]const u8,
    };
};

pub const Install = Job(Event, Answer);

/// What `run` is given. What it points at must live as long as the job.
pub const Command = struct {
    game: *const Game,
    order: contract.Order,
    /// The engine's name and version, for the log.
    engine: []const u8,
    /// The folder that keeps the logs. Null keeps none.
    logs: ?[]const u8,
    /// Whether it adds something to a game that is installed, with `Completion.run`.
    completes: bool = false,
    /// The data folder, where the install holds `Entry.installing` while it runs. Null holds nothing.
    held: ?[]const u8 = null,
};

/// What a game's description tells of its install as it goes.
pub const Run = struct {
    job: *Install,
    log: ?Io.File = null,
    /// Files that the programs the install starts are to hold as long as they run
    /// (`process.followHolding`), so that a launcher opened later knows when they end. Where the system
    /// doesn't stop them with the launcher, they may outlive it.
    held: []const Io.File = &.{},

    pub fn steps(run_: *Run, all: []const Step) Io.Cancelable!void {
        try run_.job.send(.{ .steps = all });
    }

    pub fn step(run_: *Run, index: usize) Io.Cancelable!void {
        try run_.job.send(.{ .step = index });
    }

    pub fn pass(run_: *Run, index: usize) Io.Cancelable!void {
        try run_.job.send(.{ .passed = index });
    }

    pub fn progress(run_: *Run, done: u64, total: u64) Io.Cancelable!void {
        try run_.job.send(.{ .progress = .{ .done = done, .total = total } });
    }

    /// Adds `text` to the log, without its line's end.
    pub fn line(run_: *Run, text: []const u8) contract.InspectError!void {
        const own = try std.fmt.allocPrint(run_.job.arena(), "{s}\n", .{text});
        try run_.write(own);
        try run_.job.send(.{ .line = own[0..text.len] });
    }

    pub fn whole(run_: *Run, medium_: usize) Io.Cancelable!void {
        try run_.job.send(.{ .whole = medium_ });
    }

    pub fn warn(run_: *Run, warning: Warning) Io.Cancelable!void {
        try run_.job.send(.{ .warning = warning });
    }

    /// Asks for the medium at this place in the game's `media`, and waits.
    pub fn medium(run_: *Run, index: usize) Io.Cancelable!Answer {
        return run_.job.ask(.{ .medium = index });
    }

    /// Has the settings name the folder `path`, which is about to be made, so that the next launcher
    /// deletes it if this one stops.
    pub fn making(run_: *Run, path: []const u8) Io.Cancelable!void {
        _ = try run_.job.ask(.{ .making = path });
    }

    /// The install matters more than its log: one that can't be written goes on without it.
    fn write(run_: *Run, text: []const u8) Io.Cancelable!void {
        const file = run_.log orelse return;
        file.writeStreamingAll(run_.job.io, text) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            file.close(run_.job.io);
            run_.log = null;
        };
    }
};

/// The job's work.
pub fn run(job: *Install, command: Command) Io.Cancelable!void {
    var run_: Run = .{ .job = job };
    defer if (run_.log) |file| file.close(job.io);
    const mark_file: ?Io.File = if (command.held) |folder| try hold(job.io, folder) else null;
    defer if (mark_file) |file| file.close(job.io);
    if (mark_file) |*file| run_.held = file[0..1];
    const outcome = install(&run_, command) catch |err| switch (err) {
        error.Canceled => |canceled| {
            run_.write(strings.install_log.canceled) catch {};
            return canceled;
        },
        error.OutOfMemory => Outcome{ .failed = .{ .why = .{ .unstartable = err } } },
    };
    // What was added is in place: a cancel that comes now is too late, and the launcher is told so.
    const protection = job.io.swapCancelProtection(if (command.completes and outcome == .done) .blocked else .unblocked);
    defer _ = job.io.swapCancelProtection(protection);
    if (outcome == .done) if (command.game.completion) |completion| {
        const missing = try completion.missing(job.io, command.order.folder);
        if (command.completes) job.sendLast(.{ .missing = missing }) else try job.send(.{ .missing = missing });
    };
    try run_.write(switch (outcome) {
        .done => strings.install_log.done,
        .failed => strings.install_log.failed,
    });
    if (command.completes and outcome == .done) return job.sendLast(.{ .ended = outcome });
    try job.send(.{ .ended = outcome });
}

/// Without the file the install runs all the same, and a launcher opened later doesn't know that it
/// goes on.
fn hold(io: Io, path: []const u8) Io.Cancelable!?Io.File {
    const folder = Io.Dir.cwd().createDirPathOpen(io, path, .{}) catch |err| return if (err == error.Canceled) error.Canceled else null;
    defer folder.close(io);
    return holding.take(io, folder, Entry.installing.name()) catch |err| if (err == error.Canceled) error.Canceled else null;
}

fn install(run_: *Run, command: Command) contract.InspectError!Outcome {
    const job = run_.job;
    if (command.logs) |folder| {
        const started: Io.Timestamp = .now(job.io, .real);
        if (kept.create(job.arena(), job.io, folder, "install", started)) |made| {
            run_.log = made.file;
            try job.send(.{ .log = made.path });
            try run_.write(try heading(job.arena(), command, started));
        } else |err| switch (err) {
            error.Canceled, error.OutOfMemory => |other| return other,
            else => {},
        }
    }
    if (command.completes) return command.game.completion.?.run(run_, command.order);
    setMark(job.io, command.order.folder, true) catch |err| return notMarked(err);
    const outcome = try command.game.install(run_, command.order);
    if (outcome != .done) return outcome;
    // Whatever the description made sure of, the launcher starts the game in this folder and no other.
    const looked = try condition.look(job.arena(), job.io, command.game, command.order.folder);
    if (looked == .absent) return .{ .failed = .{ .why = switch (looked.absent) {
        .missing => |file| .{ .lacks = .{ .medium = null, .file = file } },
        .unreadable => |err| .{ .unwritable = err },
        .installed, .medium, .no_folder, .nothing => .other,
    } } };
    setMark(job.io, command.order.folder, false) catch |err| return notMarked(err);
    try job.send(.{ .looked = looked });
    return .done;
}

fn setMark(io: Io, path: []const u8, unfinished: bool) !void {
    const folder = try Io.Dir.cwd().openDir(io, path, .{});
    defer folder.close(io);
    if (unfinished) _ = try mark.put(io, folder) else try mark.remove(io, folder);
}

fn notMarked(err: anyerror) Io.Cancelable!Outcome {
    return switch (err) {
        error.Canceled => error.Canceled,
        error.NoSpaceLeft, error.DiskQuota => .{ .failed = .{ .why = .full } },
        else => .{ .failed = .{ .why = .{ .unwritable = err } } },
    };
}

fn heading(arena: Allocator, command: Command, started: Io.Timestamp) Allocator.Error![]const u8 {
    const texts = strings.install_log;
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, try strings.fill(arena, if (command.completes) texts.completion else texts.heading, .{
        .game = command.game.name,
        .engine = command.engine,
        .started = try kept.Moment.of(started).words(arena),
        .folder = command.order.folder,
    }));
    for (command.order.request.sources) |source| try text.appendSlice(arena, try strings.fill(arena, texts.source, .{
        .medium = command.game.media[source.medium].name,
        .path = source.path,
    }));
    if (command.order.request.sources.len > 0 and command.order.request.release == null) try text.appendSlice(arena, texts.unknown_release);
    if (command.order.request.translation) |path| try text.appendSlice(arena, try strings.fill(arena, texts.translation, .{ .path = path }));
    if (command.order.request.original_text) try text.appendSlice(arena, texts.original);
    try text.append(arena, '\n');
    return text.items;
}

fn waitOver(job: *Install) !Outcome {
    for (0..2000) |_| {
        while (job.next()) |event| if (event == .ended) return event.ended;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "the log is kept in a file, with what was installed and how it ended" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const job: *Install = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    defer stand_in.script = .{};
    stand_in.script = .{ .acts = &.{ .{ .say = "  one" }, .{ .say = "  two" }, .make_game } };
    try job.start(run, .{Command{
        .game = &stand_in.game,
        .order = .{ .request = .{ .sources = &.{.{ .medium = 0, .path = "/discs/one" }}, .release = null, .translation = "/texts/es" }, .engine = "engine", .folder = folder },
        .engine = "Stand-in Engine 1.1.0",
        .logs = folder,
    }});
    try testing.expect(try waitOver(job) == .done);
    var entries = tmp.dir.iterate();
    const text = while (try entries.next(testing.io)) |entry| {
        if (std.mem.startsWith(u8, entry.name, "install-")) break try tmp.dir.readFileAlloc(testing.io, entry.name, arena, .unlimited);
    } else return error.TestExpectedLog;
    try testing.expect(std.mem.find(u8, text, "Stand-in Engine 1.1.0\n") != null);
    try testing.expect(std.mem.find(u8, text, "Disc 1:  /discs/one\n") != null);
    try testing.expect(std.mem.find(u8, text, "Release: unknown\n") != null);
    try testing.expect(std.mem.find(u8, text, "/texts/es\n") != null);
    try testing.expect(std.mem.find(u8, text, "\n  one\n  two\n") != null);
    try testing.expect(std.mem.endsWith(u8, text, strings.install_log.done));
}
