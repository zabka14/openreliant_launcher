//! Starting the game, and learning how it ended.

const std = @import("std");
const Io = std.Io;

const crash = @import("crash.zig");
const held = @import("held.zig");
const Job = @import("job.zig").Job;
const process = @import("process.zig");
const stand_in = @import("stand_in.zig");

pub const Event = union(enum) {
    /// The game's program runs.
    started,
    ended: Ended,
    unstartable: anyerror,
};

pub const Ended = struct {
    term: std.process.Child.Term,
    /// The end of what the engine wrote to its standard error, which says why it stopped. Its own
    /// log doesn't always.
    errors: []const u8,
    /// The file to read about a bad end: the one set aside (`crash.keep`), or the engine's own log.
    log: ?[]const u8 = null,

    pub fn success(ended: Ended) bool {
        return ended.term.success();
    }
};

/// The game while it runs. Destroying the job leaves the game running.
pub const Launch = Job(Event, void);

pub const Command = struct {
    /// The engine's program, then its arguments.
    argv: []const []const u8,
    /// The file that takes the engine's standard error, written afresh each time. Null keeps none.
    /// A file and not a pipe, so that the game can go on writing when the launcher closes.
    errors: ?[]const u8,
    /// A file that the game holds while it runs (`held.zig`), so that a launcher opened later knows.
    held: ?struct { folder: []const u8, name: []const u8 } = null,
    /// What to keep when the game ends badly.
    crash: ?crash.Source = null,
};

/// How much of the engine's standard error comes with `Ended`.
const errors_kept = 64 * 1024;

/// The job's work: starts the game and waits for it to end. What `command` points at must live as
/// long as the job.
pub fn run(job: *Launch, command: Command) Io.Cancelable!void {
    const io = job.io;
    // The game matters more than its messages: without the file it starts all the same.
    const file: ?Io.File = if (command.errors) |path| try openErrors(io, path) else null;
    defer if (file) |opened| opened.close(io);
    const mark: ?Io.File = if (command.held) |place| try hold(io, place.folder, place.name) else null;
    const started: Io.Timestamp = .now(io, .real);
    const spawned = process.start(io, command.argv, .{
        .stderr = if (file) |opened| .{ .file = opened } else .ignore,
        .held = if (mark) |*opened| opened[0..1] else &.{},
    });
    // From here on only the game holds it.
    if (mark) |opened| opened.close(io);
    var child = spawned catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => return job.send(.{ .unstartable = err }),
    };
    try job.send(.started);
    // Cancelled as the launcher closes, it leaves the game to the player.
    const term: std.process.Child.Term = child.wait(io) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => .{ .unknown = 0 },
    };
    const errors = if (file) |opened| crash.readEnd(job.arena(), io, opened, errors_kept) catch "" else "";
    var ended: Ended = .{ .term = term, .errors = errors };
    if (!ended.success()) if (command.crash) |source| {
        ended.log = crash.keep(job.arena(), io, source, .{
            .started = started,
            .ended = .now(io, .real),
            .term = term,
            .errors = errors,
        }) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => null,
        };
    };
    try job.send(.{ .ended = ended });
}

/// Without the file the game starts all the same, and a launcher opened later doesn't know it runs.
fn hold(io: Io, path: []const u8, name: []const u8) Io.Cancelable!?Io.File {
    const folder = Io.Dir.cwd().createDirPathOpen(io, path, .{}) catch |err| return if (err == error.Canceled) error.Canceled else null;
    defer folder.close(io);
    return held.take(io, folder, name) catch |err| if (err == error.Canceled) error.Canceled else null;
}

fn openErrors(io: Io, path: []const u8) Io.Cancelable!?Io.File {
    const folder = std.fs.path.dirname(path) orelse ".";
    Io.Dir.cwd().createDirPath(io, folder) catch |err| if (err == error.Canceled) return error.Canceled;
    return Io.Dir.cwd().createFile(io, path, .{ .read = true }) catch |err| switch (err) {
        error.Canceled => |canceled| canceled,
        else => null,
    };
}

const testing = std.testing;

/// Waits for the event a launch starts with. The program may run a moment before it is sent.
fn waitStarted(job: *Launch) !void {
    for (0..2000) |_| {
        if (job.next()) |event| return testing.expectEqual(Event.started, event);
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

/// Waits for the event a launch ends with, past the one it starts with.
fn waitEvent(job: *Launch) !Event {
    for (0..2000) |_| {
        if (job.next()) |event| if (event != .started) return event;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "the game runs until it ends, and says how it ended" {
    var engine: stand_in.Program = try .create("engine");
    defer engine.destroy();
    try engine.reply("play", .{ .stdout = "unread\n", .stderr = "error: Broken\n", .exit = 1 });
    try engine.hold();
    const errors = try std.fs.path.join(engine.arena(), &.{ engine.folder, "logs", "errors.txt" });

    const job: *Launch = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(run, .{Command{ .argv = &.{ engine.path, "--play", "the folder" }, .errors = errors }});
    try testing.expectEqualStrings("--play\nthe folder\n", try engine.arguments());
    try waitStarted(job);
    try testing.expectEqual(null, job.next());
    try testing.expect(!job.isOver());

    try engine.release();
    const ended = (try waitEvent(job)).ended;
    try testing.expect(!ended.success());
    try testing.expectEqual(1, ended.term.exited);
    try testing.expectEqualStrings("error: Broken\n", ended.errors);
}

test "a game that ends well says so, with or without a file for its messages" {
    var engine: stand_in.Program = try .create("engine");
    defer engine.destroy();
    // Where the file can't be made, since a file stands where its folder goes.
    const blocked = try std.fs.path.join(engine.arena(), &.{ engine.path, "errors.txt" });
    for ([_]?[]const u8{ null, blocked }) |errors| {
        const job: *Launch = try .create(testing.allocator, testing.io, null);
        defer job.destroy();
        try job.start(run, .{Command{ .argv = &.{engine.path}, .errors = errors }});
        const ended = (try waitEvent(job)).ended;
        try testing.expect(ended.success());
        try testing.expectEqualStrings("", ended.errors);
    }
}

test "only the end of long messages is kept" {
    var engine: stand_in.Program = try .create("engine");
    defer engine.destroy();
    const long = try engine.arena().alloc(u8, errors_kept + 100);
    @memset(long, '.');
    @memcpy(long[long.len - 4 ..], "last");
    try engine.reply("play", .{ .stderr = long });
    const errors = try std.fs.path.join(engine.arena(), &.{ engine.folder, "errors.txt" });
    const job: *Launch = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(run, .{Command{ .argv = &.{engine.path}, .errors = errors }});
    const ended = (try waitEvent(job)).ended;
    try testing.expectEqual(errors_kept, ended.errors.len);
    try testing.expect(std.mem.endsWith(u8, ended.errors, ".last"));
}

test "an engine that is gone can't be started" {
    const job: *Launch = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(run, .{Command{ .argv = &.{"no-such-folder/engine"}, .errors = null }});
    try testing.expectEqual(error.FileNotFound, (try waitEvent(job)).unstartable);
}

test "the game goes on when the launcher closes" {
    var engine: stand_in.Program = try .create("engine");
    defer engine.destroy();
    try engine.hold();
    const job: *Launch = try .create(testing.allocator, testing.io, null);
    try job.start(run, .{Command{ .argv = &.{engine.path}, .errors = null }});
    _ = try engine.arguments();
    job.destroy();
    try engine.release();
    try engine.waitEnd();
}
