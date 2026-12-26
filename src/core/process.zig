//! Running other programs, the engine and its tools: with no console window, nothing to read on
//! their standard input, and from their own folder. They are console programs, and a window would
//! open for each if the launcher, which has no console, started them as they are.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Child = std.process.Child;

const stand_in = @import("stand_in.zig");

pub const Error = std.process.RunError;
pub const Result = std.process.RunResult;

pub const Limits = struct {
    /// How long the program may take. It is stopped after that, with `error.Timeout`.
    time: Io.Duration,
    /// How much it may write to each output. It is stopped after that, with `error.StreamTooLong`.
    output: usize,
};

/// Runs the program whose path is `argv[0]` to its end, and returns what it wrote, in `arena`.
/// Cancelling stops it.
pub fn run(arena: Allocator, io: Io, argv: []const []const u8, limits: Limits) Error!Result {
    const time: Io.Timeout = .{ .duration = .{ .raw = limits.time, .clock = .awake } };
    const deadline = time.toDeadline(io);
    var child = try start(io, argv, .{ .stdout = .pipe, .stderr = .pipe });
    // The pipes are taken from the child so that they are closed last. On Windows, a reader that
    // stops waits for its reads to end, which they do only once the program has: stopping the
    // program has to come first, where `std.process.run` does it after.
    const pipes = [_]Io.File{ child.stdout.?, child.stderr.? };
    child.stdout = null;
    child.stderr = null;
    defer Io.File.closeMany(io, &pipes);
    var buffer: Io.File.MultiReader.Buffer(pipes.len) = undefined;
    var reader: Io.File.MultiReader = undefined;
    reader.init(arena, io, buffer.toStreams(), &pipes);
    defer reader.deinit();
    defer child.kill(io);

    while (reader.fill(64, deadline)) |_| {
        for (0..pipes.len) |index| {
            if (reader.reader(index).buffered().len > limits.output) return error.StreamTooLong;
        }
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => |other| return other,
    }
    try reader.checkAnyError();
    const term = try child.wait(io);
    return .{ .term = term, .stdout = try reader.toOwnedSlice(0), .stderr = try reader.toOwnedSlice(1) };
}

/// What a program that `start` starts is given.
pub const Outputs = struct {
    /// Where its outputs go: nowhere, a file, or a pipe that the caller reads.
    stdout: std.process.SpawnOptions.StdIo = .ignore,
    stderr: std.process.SpawnOptions.StdIo = .ignore,
    /// Files that it holds for as long as it runs (`held.zig`).
    held: []const Io.File = &.{},
};

/// Starts the program whose path is `argv[0]`, for the caller to wait for or to stop.
pub fn start(io: Io, argv: []const []const u8, outputs: Outputs) std.process.SpawnError!Child {
    return std.process.spawn(io, .{
        .exe = .{ .path = .cwd() },
        .argv = argv,
        .cwd = folderOf(argv[0]),
        .stdin = .ignore,
        .stdout = outputs.stdout,
        .stderr = outputs.stderr,
        .inherit_files = outputs.held,
        .create_no_window = true,
    });
}

fn folderOf(program: []const u8) Child.Cwd {
    return if (std.fs.path.dirname(program)) |folder| .{ .path = folder } else .inherit;
}

const testing = std.testing;
const test_limits: Limits = .{ .time = .fromSeconds(10), .output = 4096 };

test "a program's outputs and its exit code come back" {
    var program: stand_in.Program = try .create("tool");
    defer program.destroy();
    try program.reply("install", .{ .stdout = "one\ntwo\n", .stderr = "three\n", .exit = 7 });
    const result = try run(program.arena(), testing.io, &.{ program.path, "install", "a folder" }, test_limits);
    try testing.expectEqualStrings("one\ntwo\n", result.stdout);
    try testing.expectEqualStrings("three\n", result.stderr);
    try testing.expectEqual(7, result.term.exited);
    try testing.expectEqualStrings("install\na folder\n", try program.arguments());
}

test "a program that takes too long, or writes too much, is stopped" {
    var program: stand_in.Program = try .create("tool");
    defer program.destroy();
    try program.reply("play", .{ .stdout = "more than ten bytes" });
    try testing.expectError(error.StreamTooLong, run(program.arena(), testing.io, &.{program.path}, .{ .time = .fromSeconds(10), .output = 10 }));
    try program.hold();
    const started: Io.Timestamp = .now(testing.io, .awake);
    try testing.expectError(error.Timeout, run(program.arena(), testing.io, &.{program.path}, .{ .time = .fromMilliseconds(300), .output = 4096 }));
    // Stopped, not waited for.
    try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 5);
}

test "cancelling stops the program" {
    var program: stand_in.Program = try .create("tool");
    defer program.destroy();
    try program.hold();
    var running = try testing.io.concurrent(run, .{ testing.allocator, testing.io, &.{program.path}, test_limits });
    _ = try program.arguments();
    const started: Io.Timestamp = .now(testing.io, .awake);
    try testing.expectError(error.Canceled, running.cancel(testing.io));
    try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 5);
}

test "a program that isn't there is an error" {
    var program: stand_in.Program = try .create("tool");
    defer program.destroy();
    const missing = try std.fmt.allocPrint(program.arena(), "{s}-missing", .{program.path});
    try testing.expectError(error.FileNotFound, run(program.arena(), testing.io, &.{missing}, test_limits));
    try testing.expectError(error.FileNotFound, start(testing.io, &.{missing}, .{}));
}
