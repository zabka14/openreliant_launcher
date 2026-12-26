//! What the engine can tell of the player's machine and of the game, such as the controllers it sees.
//! A game's description says which questions there are. The engine answers in text, which the launcher
//! shows as it is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const Job = @import("job.zig").Job;
const process = @import("process.zig");
const stand_in = @import("stand_in.zig");

pub const Description = struct {
    /// What it lists, on its button and over the answer.
    label: []const u8,
    /// A short line about it.
    explanation: []const u8,
    /// What the engine is given to answer for the game installed in `folder`.
    arguments: *const fn (arena: Allocator, folder: []const u8) Allocator.Error![]const []const u8,
};

pub const Answer = struct {
    /// All it wrote, which may be nothing.
    text: [:0]const u8,
    /// Whether it ended by itself with one of the codes of an answer: 0, or 1 for one that isn't good
    /// news, such as no controller.
    whole: bool,
};

pub const Listing = Job(union(enum) {
    answer: Answer,
    failed: anyerror,
}, void);

/// The engine reads every mission of the game and of the mods, which takes it a second or two. A
/// disk that sleeps or an antivirus can add to that.
const limits: process.Limits = .{ .time = .fromSeconds(60), .output = 256 * 1024 };

/// The job's work: runs `argv`, which must live as long as the job, and sends what it wrote.
pub fn run(job: *Listing, argv: []const []const u8) Io.Cancelable!void {
    return runWithin(job, argv, limits);
}

fn runWithin(job: *Listing, argv: []const []const u8, given: process.Limits) Io.Cancelable!void {
    const arena = job.arena();
    const result = process.run(arena, job.io, argv, given) catch |err| return switch (err) {
        error.Canceled => error.Canceled,
        error.Timeout => job.send(.{ .failed = error.TookTooLong }),
        else => job.send(.{ .failed = err }),
    };
    const text = readable(arena, &.{ result.stdout, result.stderr }) catch |err| return job.send(.{ .failed = err });
    try job.send(.{ .answer = .{
        .text = text,
        .whole = switch (result.term) {
            .exited => |code| code <= 1,
            else => false,
        },
    } });
}

/// `outputs` one after the other, as text that can be shown: a controller can have any bytes in its
/// name.
fn readable(arena: Allocator, outputs: []const []const u8) Allocator.Error![:0]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (outputs) |output| {
        const trimmed = std.mem.trimEnd(u8, output, " \t\r\n");
        if (trimmed.len == 0) continue;
        if (text.items.len > 0) try text.appendSlice(arena, "\n\n");
        const valid = try std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(trimmed)});
        for (valid) |byte| switch (byte) {
            '\r' => {},
            '\n', '\t', ' '...0x7E, 0x80...0xFF => try text.append(arena, byte),
            else => try text.append(arena, '?'),
        };
    }
    return text.toOwnedSliceSentinel(arena, 0);
}

const testing = std.testing;

/// Runs the stand-in in a job, for `check` to look at what it sent.
fn expectSent(program: *stand_in.Program, given: process.Limits, check: anytype) !void {
    const job: *Listing = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(runWithin, .{ @as([]const []const u8, &.{ program.path, "list" }), given });
    for (0..2000) |_| {
        if (job.next()) |event| return check.look(event);
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "what the engine writes comes as text, whatever its bytes" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    for ([_]struct { stand_in.Program.Reply, []const u8, bool }{
        .{ .{ .stdout = "1. Stick\r\n   axes\r\n" }, "1. Stick\n   axes", true },
        .{ .{ .stdout = "none\n", .stderr = "error: Odd\n", .exit = 1 }, "none\n\nerror: Odd", true },
        .{ .{ .stdout = "a\x00b\x1B\xFFc" }, "a?b?\u{FFFD}c", true },
        .{ .{}, "", true },
        .{ .{ .stdout = "half", .exit = 3 }, "half", false },
    }) |case| {
        const reply, const text, const whole = case;
        try program.reply("play", reply);
        try expectSent(&program, limits, struct {
            text: []const u8,
            whole: bool,
            fn look(expected: @This(), event: anytype) !void {
                try testing.expectEqualStrings(expected.text, event.answer.text);
                try testing.expectEqual(expected.whole, event.answer.whole);
            }
        }{ .text = text, .whole = whole });
    }
}

test "an engine that writes too much or takes too long is stopped" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    const Fails = struct {
        err: anyerror,
        fn look(expected: @This(), event: anytype) !void {
            try testing.expectEqual(expected.err, event.failed);
        }
    };
    try program.reply("play", .{ .stdout = "more than ten bytes" });
    try expectSent(&program, .{ .time = limits.time, .output = 10 }, Fails{ .err = error.StreamTooLong });
    try program.hold();
    try expectSent(&program, .{ .time = .fromMilliseconds(300), .output = limits.output }, Fails{ .err = error.TookTooLong });
}
