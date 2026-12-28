//! Running other programs, the engine and its tools: with no console window, nothing to read on
//! their standard input, and from their own folder. They are console programs, and a window would
//! open for each if the launcher, which has no console, started them as they are.

const std = @import("std");
const builtin = @import("builtin");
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

/// Which output of a program a line comes from.
pub const Output = enum { stdout, stderr };

/// How long `follow` waits between two calls of `tick`, at most.
const tick_wait: Io.Duration = .fromMilliseconds(100);

/// A line longer than this comes in pieces.
const longest_line = 16 * 1024;

pub const FollowError = Allocator.Error || std.process.SpawnError || Child.WaitError || Io.Batch.AwaitConcurrentError || error{ReadFailed};

/// Runs the program whose path is `argv[0]` to its end, and gives `reader` what it writes as it comes:
/// `reader.line(output, text)` for each line, without its end, and `reader.tick()` several times a
/// second. An error of either stops the program, and so does cancelling: with everything it started,
/// and before this returns. On Windows it stops as well when the launcher itself is killed.
pub fn follow(gpa: Allocator, io: Io, argv: []const []const u8, reader: anytype) (FollowError || ErrorOf(@TypeOf(reader)))!Child.Term {
    return followHolding(gpa, io, argv, &.{}, reader);
}

/// As `follow`, and the program holds the files `held` as long as it runs (`held.zig`). Where the
/// system doesn't stop it with the launcher, on Linux and macOS, a launcher opened later sees that it
/// still runs, and waits for its end.
pub fn followHolding(gpa: Allocator, io: Io, argv: []const []const u8, held: []const Io.File, reader: anytype) (FollowError || ErrorOf(@TypeOf(reader)))!Child.Term {
    var tree: Tree = try .open();
    defer tree.close();
    var child = try startWith(io, argv, .{ .stdout = .pipe, .stderr = .pipe, .held = held }, true);
    // Closed last, as in `run`.
    const pipes = [_]Io.File{ child.stdout.?, child.stderr.? };
    child.stdout = null;
    child.stderr = null;
    defer Io.File.closeMany(io, &pipes);
    var buffer: Io.File.MultiReader.Buffer(pipes.len) = undefined;
    var outputs: Io.File.MultiReader = undefined;
    outputs.init(gpa, io, buffer.toStreams(), &pipes);
    defer outputs.deinit();
    defer tree.kill(&child, io);
    try tree.adopt(&child);

    var ticked: Io.Timestamp = .now(io, .awake);
    while (true) {
        const more = if (outputs.fill(64, .{ .duration = .{ .raw = tick_wait, .clock = .awake } })) |_| true else |err| switch (err) {
            error.EndOfStream => false,
            error.Timeout => true,
            else => |other| return other,
        };
        for (std.enums.values(Output), 0..) |output, index| {
            const pending = outputs.reader(index);
            while (std.mem.findScalar(u8, pending.buffered(), '\n')) |end| {
                try reader.line(output, std.mem.trimEnd(u8, pending.buffered()[0..end], "\r"));
                pending.toss(end + 1);
            }
            const rest = pending.buffered();
            if (rest.len > longest_line or (!more and rest.len > 0)) {
                try reader.line(output, rest);
                pending.toss(rest.len);
            }
        }
        if (!more) break;
        const now: Io.Timestamp = .now(io, .awake);
        if (ticked.durationTo(now).nanoseconds < tick_wait.nanoseconds) continue;
        ticked = now;
        try reader.tick();
    }
    outputs.checkAnyError() catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        error.OutOfMemory => |other| return other,
        else => return error.ReadFailed,
    };
    return child.wait(io);
}

fn ErrorOf(comptime Reader: type) type {
    const Methods = if (@typeInfo(Reader) == .pointer) @typeInfo(Reader).pointer.child else Reader;
    return @typeInfo(@typeInfo(@TypeOf(Methods.line)).@"fn".return_type.?).error_union.error_set ||
        @typeInfo(@typeInfo(@TypeOf(Methods.tick)).@"fn".return_type.?).error_union.error_set;
}

/// A program and all that it starts, to stop together: a job object on Windows, and a process group
/// elsewhere, which a program can leave if it means to.
const Tree = if (builtin.os.tag == .windows) struct {
    /// Null when the system gives none: the program is then stopped alone.
    job: ?windows.HANDLE,

    const windows = std.os.windows;

    fn open() error{}!Tree {
        const job = CreateJobObjectW(null, null) orelse return .{ .job = null };
        // The system closes the launcher's handles when the launcher ends, however it ends.
        var limits: ExtendedLimits = .{ .basic = .{ .flags = kill_on_close } };
        if (SetInformationJobObject(job, extended_limits, &limits, @sizeOf(ExtendedLimits)) == 0) std.log.warn("a program may outlive the launcher", .{});
        return .{ .job = job };
    }

    fn close(tree: *Tree) void {
        if (tree.job) |job| windows.CloseHandle(job);
    }

    /// Takes the program in, then lets it go on: it starts nothing before.
    fn adopt(tree: *Tree, child: *Child) error{Unexpected}!void {
        if (tree.job) |job| if (AssignProcessToJobObject(job, child.id.?) == 0) {
            windows.CloseHandle(job);
            tree.job = null;
        };
        if (ResumeThread(child.thread_handle) == std.math.maxInt(u32)) return error.Unexpected;
    }

    fn kill(tree: *Tree, child: *Child, io: Io) void {
        if (child.id == null) return;
        if (tree.job) |job| _ = TerminateJobObject(job, 1);
        child.kill(io);
    }

    const kill_on_close = 0x2000;
    const extended_limits = 9;

    /// The system's `JOBOBJECT_EXTENDED_LIMIT_INFORMATION`.
    const ExtendedLimits = extern struct {
        basic: extern struct {
            process_time: i64 = 0,
            job_time: i64 = 0,
            flags: u32,
            least_memory: usize = 0,
            most_memory: usize = 0,
            processes: u32 = 0,
            affinity: usize = 0,
            priority: u32 = 0,
            scheduling: u32 = 0,
        },
        transfers: [6]u64 = @splat(0),
        process_memory: usize = 0,
        job_memory: usize = 0,
        peak_process_memory: usize = 0,
        peak_job_memory: usize = 0,
    };

    extern "kernel32" fn CreateJobObjectW(security: ?*anyopaque, name: ?[*:0]const u16) callconv(.winapi) ?windows.HANDLE;
    extern "kernel32" fn SetInformationJobObject(job: windows.HANDLE, kind: c_int, limits: *const ExtendedLimits, size: u32) callconv(.winapi) c_int;
    extern "kernel32" fn AssignProcessToJobObject(job: windows.HANDLE, process: windows.HANDLE) callconv(.winapi) c_int;
    extern "kernel32" fn TerminateJobObject(job: windows.HANDLE, code: u32) callconv(.winapi) c_int;
    extern "kernel32" fn ResumeThread(thread: windows.HANDLE) callconv(.winapi) u32;
} else struct {
    fn open() error{}!Tree {
        return .{};
    }

    fn close(_: *Tree) void {}

    /// `startWith` put it in a group of its own.
    fn adopt(_: *Tree, _: *Child) error{}!void {}

    fn kill(_: *Tree, child: *Child, io: Io) void {
        // The group has the number of its first program, which stays taken until that is waited for.
        std.posix.kill(-(child.id orelse return), .KILL) catch {};
        child.kill(io);
    }
};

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
    return startWith(io, argv, outputs, false);
}

/// With `tree`, the program is ready for `Tree.adopt`.
fn startWith(io: Io, argv: []const []const u8, outputs: Outputs, tree: bool) std.process.SpawnError!Child {
    return std.process.spawn(io, .{
        .exe = .{ .path = .cwd() },
        .argv = argv,
        .cwd = folderOf(argv[0]),
        .stdin = .ignore,
        .stdout = outputs.stdout,
        .stderr = outputs.stderr,
        .inherit_files = outputs.held,
        .create_no_window = true,
        .pgid = if (builtin.os.tag != .windows and tree) 0 else null,
        .start_suspended = builtin.os.tag == .windows and tree,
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

const module = @This();

/// What `follow` gave, as text.
const TestReader = struct {
    arena: Allocator,
    text: std.ArrayList(u8) = .empty,
    ticks: usize = 0,

    fn follow(reader: *TestReader, path: []const u8) !Child.Term {
        return module.follow(testing.allocator, testing.io, &.{ path, "install" }, reader);
    }

    fn followHolding(reader: *TestReader, path: []const u8, held: []const Io.File) !Child.Term {
        return module.followHolding(testing.allocator, testing.io, &.{ path, "install" }, held, reader);
    }

    fn line(reader: *TestReader, output: Output, text: []const u8) Allocator.Error!void {
        try reader.text.print(reader.arena, "{t}:{s}\n", .{ output, text });
    }

    fn tick(reader: *TestReader) error{}!void {
        reader.ticks += 1;
    }
};

test "a program's lines come while it runs" {
    var program: stand_in.Program = try .create("tool");
    defer program.destroy();
    try program.reply("install", .{ .stdout = "one\r\n  two\nlast", .exit = 3 });
    try program.hold();
    var reader: TestReader = .{ .arena = program.arena() };
    var running = try testing.io.concurrent(TestReader.follow, .{ &reader, program.path });
    defer _ = running.cancel(testing.io) catch {};
    _ = try program.arguments();
    // The time of a few ticks.
    try testing.io.sleep(.fromMilliseconds(500), .awake);
    try program.release();
    const term = try running.await(testing.io);
    try testing.expectEqual(3, term.exited);
    try testing.expectEqualStrings("stdout:one\nstdout:  two\nstdout:last\n", reader.text.items);
    try testing.expect(reader.ticks > 1);
}

test "cancelling stops the program that is followed, and what it started" {
    var program: stand_in.Program = try .create("tool");
    defer program.destroy();
    try program.hold();
    try program.startAnother();
    var reader: TestReader = .{ .arena = program.arena() };
    var running = try testing.io.concurrent(TestReader.follow, .{ &reader, program.path });
    _ = try program.arguments();
    try program.waitAnother();
    try testing.expectError(error.Canceled, running.cancel(testing.io));
    // Either would end by itself now, and say so.
    try program.release();
    try testing.io.sleep(.fromMilliseconds(300), .awake);
    try testing.expectError(error.FileNotFound, program.tmp.dir.access(testing.io, "ended.txt", .{}));
    try testing.expectError(error.FileNotFound, program.tmp.dir.access(testing.io, "another-ended.txt", .{}));
}

test "a program that is followed holds what it is given, until it ends" {
    const held = @import("held.zig");
    const io = testing.io;
    var program: stand_in.Program = try .create("tool");
    defer program.destroy();
    try program.hold();
    const given = [_]Io.File{try held.take(io, program.tmp.dir, "given")};
    var own = true;
    defer if (own) given[0].close(io);
    var reader: TestReader = .{ .arena = program.arena() };
    var running = try io.concurrent(TestReader.followHolding, .{ &reader, program.path, &given });
    defer _ = running.cancel(io) catch {};
    _ = try program.arguments();
    // The launcher that started it is gone: the program holds it alone.
    given[0].close(io);
    own = false;
    try testing.expect(held.isHeld(io, program.tmp.dir, "given"));
    try program.release();
    _ = try running.await(io);
    try testing.expect(!held.isHeld(io, program.tmp.dir, "given"));
}
