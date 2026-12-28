//! The course of an install, made from its events alone: which step runs, how far it is, what the
//! installer said, and how it ended. It reads nothing and starts nothing, so a screen can show it and a
//! test can play it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const install = @import("install.zig");
const Event = install.Event;

pub const Flow = struct {
    gpa: Allocator,
    phase: Phase = .running,
    steps: []const install.Step = &.{},
    /// The place in `steps` of the one that runs, or that the install stopped at.
    step: usize = 0,
    /// Of that step. Null while it doesn't tell.
    progress: ?install.Progress = null,
    /// The places in `steps` of the ones that the player went on without.
    passed: std.ArrayList(usize) = .empty,
    lines: std.ArrayList([]const u8) = .empty,
    /// How many of `lines` came before the step that runs, or before it went on after waiting.
    lines_before: usize = 0,
    warnings: std.ArrayList(install.Warning) = .empty,
    /// The place in `steps` of one that failed without stopping the install.
    refused: ?usize = null,
    /// The media that are copied whole, by their places in the game's `media`.
    whole: std.ArrayList(usize) = .empty,
    /// The file that keeps the lines.
    log: ?[]const u8 = null,

    pub const Phase = union(enum) {
        running,
        /// It needs the medium at this place in the game's `media`.
        waiting: usize,
        done,
        failed: install.Failure,
        canceled,

        pub fn isEnd(phase: Phase) bool {
            return switch (phase) {
                .running, .waiting => false,
                .done, .failed, .canceled => true,
            };
        }
    };

    /// Where a step is.
    pub const Mark = enum { ahead, runs, stopped, passed, over };

    pub fn deinit(flow: *Flow) void {
        flow.passed.deinit(flow.gpa);
        flow.lines.deinit(flow.gpa);
        flow.warnings.deinit(flow.gpa);
        flow.whole.deinit(flow.gpa);
        flow.* = undefined;
    }

    /// Takes in what the install did. What `event` points at must live as long as the flow.
    pub fn take(flow: *Flow, event: Event) Allocator.Error!void {
        // The first end is the one.
        if (flow.phase.isEnd()) return;
        switch (event) {
            .steps => |steps| flow.steps = steps,
            .step => |index| {
                flow.phase = .running;
                // A step doesn't start twice, and none goes back.
                if (index <= flow.step) return;
                flow.step = index;
                flow.lines_before = flow.lines.items.len;
                flow.progress = null;
            },
            .passed => |index| try flow.passed.append(flow.gpa, index),
            .progress => |progress| flow.progress = .{ .done = @min(progress.done, progress.total), .total = progress.total },
            .line => |line| try flow.lines.append(flow.gpa, line),
            .medium => |medium| flow.phase = .{ .waiting = medium },
            .warning => |warning| {
                if (warning == .without_translation) flow.refused = flow.step;
                try flow.warnings.append(flow.gpa, warning);
            },
            .whole => |medium| try flow.whole.append(flow.gpa, medium),
            .log => |path| flow.log = path,
            // These are for the launcher.
            .making, .left, .held, .missing, .looked => {},
            .ended => |outcome| flow.phase = switch (outcome) {
                .done => .done,
                .failed => |failure| .{ .failed = failure },
            },
        }
    }

    /// The medium it waited for was given, or passed over.
    pub fn answered(flow: *Flow) void {
        if (flow.phase != .waiting) return;
        flow.phase = .running;
        flow.lines_before = flow.lines.items.len;
    }

    /// The install has stopped, and sends nothing more. Without an end of its own it was cancelled.
    pub fn stopped(flow: *Flow) void {
        if (!flow.phase.isEnd()) flow.phase = .canceled;
    }

    /// The last line of the step that runs. Null while it has none.
    pub fn lastLine(flow: *const Flow) ?[]const u8 {
        const lines = flow.lines.items;
        return if (lines.len > flow.lines_before) lines[lines.len - 1] else null;
    }

    pub fn markOf(flow: *const Flow, index: usize) Mark {
        if (std.mem.findScalar(usize, flow.passed.items, index) != null) return .passed;
        if (index == flow.refused) return .stopped;
        if (flow.phase == .done or index < flow.step) return .over;
        if (index > flow.step) return .ahead;
        return if (flow.phase.isEnd()) .stopped else .runs;
    }

    /// How far the step that runs is, from 0 to 1. Null when it doesn't tell.
    pub fn fraction(flow: *const Flow) ?f32 {
        if (flow.phase == .done) return 1;
        const progress = flow.progress orelse return null;
        if (progress.total == 0) return null;
        return @floatCast(@as(f64, @floatFromInt(progress.done)) / @as(f64, @floatFromInt(progress.total)));
    }
};

const test_steps = [_]install.Step{ .{ .label = "Unpack" }, .{ .label = "Copy" }, .{ .label = "Copy more" } };

fn play(events: []const Event) !Flow {
    var flow: Flow = .{ .gpa = testing.allocator };
    errdefer flow.deinit();
    for (events) |event| try flow.take(event);
    return flow;
}

fn expectMarks(expected: [test_steps.len]Flow.Mark, flow: *const Flow) !void {
    for (expected, 0..) |mark, index| try testing.expectEqual(mark, flow.markOf(index));
}

test "a translation that is refused stops its step alone" {
    var flow = try play(&.{ .{ .steps = &test_steps }, .{ .step = 2 }, .{ .warning = .{ .without_translation = .{ .why = .busy } } }, .{ .ended = .done } });
    defer flow.deinit();
    try expectMarks(.{ .over, .over, .stopped }, &flow);
}

test "the steps follow one another to the end" {
    var flow = try play(&.{ .{ .steps = &test_steps }, .{ .step = 0 }, .{ .line = "one" } });
    defer flow.deinit();
    try expectMarks(.{ .runs, .ahead, .ahead }, &flow);
    try testing.expectEqual(null, flow.fraction());
    try flow.take(.{ .step = 1 });
    try flow.take(.{ .progress = .{ .done = 25, .total = 100 } });
    try expectMarks(.{ .over, .runs, .ahead }, &flow);
    try testing.expectEqual(0.25, flow.fraction().?);
    // Each step starts from nothing.
    try flow.take(.{ .step = 2 });
    try testing.expectEqual(null, flow.fraction());
    try flow.take(.{ .line = "two" });
    try flow.take(.{ .ended = .done });
    try expectMarks(.{ .over, .over, .over }, &flow);
    try testing.expectEqual(1, flow.fraction().?);
    try testing.expectEqual(2, flow.lines.items.len);
}

test "a failure keeps the step it came at, and nothing comes after it" {
    var flow = try play(&.{
        .{ .steps = &test_steps },
        .{ .step = 1 },
        .{ .ended = .{ .failed = .{ .why = .full, .said = "no room" } } },
        .{ .step = 2 },
        .{ .ended = .done },
    });
    defer flow.deinit();
    flow.stopped();
    try testing.expect(flow.phase.failed.why == .full);
    try expectMarks(.{ .over, .stopped, .ahead }, &flow);
}

test "an install waits for a medium, and goes on once it has an answer" {
    var flow = try play(&.{ .{ .steps = &test_steps }, .{ .step = 1 }, .{ .medium = 1 } });
    defer flow.deinit();
    try testing.expectEqual(1, flow.phase.waiting);
    try flow.take(.{ .line = "one" });
    try testing.expectEqualStrings("one", flow.lastLine().?);
    try expectMarks(.{ .over, .runs, .ahead }, &flow);
    flow.answered();
    try testing.expect(flow.phase == .running);
    try testing.expectEqual(null, flow.lastLine());
}

test "a step that the player went on without isn't done" {
    var flow = try play(&.{ .{ .steps = &test_steps }, .{ .step = 1 }, .{ .medium = 1 } });
    defer flow.deinit();
    flow.answered();
    try flow.take(.{ .passed = 1 });
    try flow.take(.{ .step = 2 });
    try expectMarks(.{ .over, .passed, .runs }, &flow);
    try flow.take(.{ .ended = .done });
    try expectMarks(.{ .over, .passed, .over }, &flow);
}

test "an install that stops without an end was cancelled" {
    var flow = try play(&.{ .{ .steps = &test_steps }, .{ .warning = .{ .without_medium = 1 } } });
    defer flow.deinit();
    try testing.expectEqual(1, flow.warnings.items.len);
    flow.stopped();
    try testing.expect(flow.phase == .canceled);
    try testing.expect(flow.phase.isEnd());
}

test "a step doesn't go back, nor over its end" {
    var flow = try play(&.{ .{ .steps = &test_steps }, .{ .step = 2 }, .{ .step = 1 }, .{ .progress = .{ .done = 130, .total = 100 } } });
    defer flow.deinit();
    try testing.expectEqual(2, flow.step);
    try testing.expectEqual(1, flow.fraction().?);
}
