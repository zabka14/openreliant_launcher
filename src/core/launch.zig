//! Starting the game, and learning how it ended.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const Job = @import("job.zig").Job;
const process = @import("process.zig");
const stand_in = @import("stand_in.zig");

pub const Event = union(enum) {
    ended: Ended,
    unstartable: anyerror,
};

pub const Ended = struct {
    term: std.process.Child.Term,
    /// The end of what the engine wrote to its standard error, which says why it stopped. Its own
    /// log doesn't always.
    errors: []const u8,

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
    var child = process.start(io, command.argv, .{
        .stderr = if (file) |opened| .{ .file = opened } else .ignore,
    }) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => return job.send(.{ .unstartable = err }),
    };
    // Cancelled as the launcher closes, it leaves the game to the player.
    const term: std.process.Child.Term = child.wait(io) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        else => .{ .unknown = 0 },
    };
    const errors = if (file) |opened| readEnd(job.arena(), io, opened) catch "" else "";
    try job.send(.{ .ended = .{ .term = term, .errors = errors } });
}

fn openErrors(io: Io, path: []const u8) Io.Cancelable!?Io.File {
    const folder = std.fs.path.dirname(path) orelse ".";
    Io.Dir.cwd().createDirPath(io, folder) catch |err| if (err == error.Canceled) return error.Canceled;
    return Io.Dir.cwd().createFile(io, path, .{ .read = true }) catch |err| switch (err) {
        error.Canceled => |canceled| canceled,
        else => null,
    };
}

fn readEnd(arena: Allocator, io: Io, file: Io.File) ![]const u8 {
    const length = try file.length(io);
    const buffer = try arena.alloc(u8, @intCast(@min(length, errors_kept)));
    return buffer[0..try file.readPositionalAll(io, buffer, length - buffer.len)];
}

const testing = std.testing;

/// Waits for the event a launch ends with.
fn waitEvent(job: *Launch) !Event {
    for (0..2000) |_| {
        if (job.next()) |event| return event;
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
