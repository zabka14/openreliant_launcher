//! A long operation, such as a download, an install or a copy, which runs apart from the interface
//! so that the interface never freezes. The work sends events, which the interface reads at each
//! frame with `next`. Where the work needs an answer, such as the next disc, it sends a question and
//! waits. The interface cancels a job without waiting for it to stop.
//!
//! The work is a function that takes the job, then its own arguments:
//!
//! ```zig
//! const Copy = Job(union(enum) { progress: f32, done, failed: anyerror }, void);
//!
//! fn copy(job: *Copy, from: []const u8) std.Io.Cancelable!void {
//!     try job.send(.{ .progress = 0.5 });
//!     ...
//! }
//!
//! const job: *Copy = try .create(gpa, io, wake);
//! defer job.destroy();
//! try job.start(copy, .{from});
//! // At each frame:
//! while (job.next()) |event| switch (event) { ... }
//! if (job.isOver()) ...
//! ```
//!
//! The work uses `job.io` for all it does with files, programs and the network. Cancelling makes the
//! call it is waiting in return `error.Canceled`, which the work passes on after it has put things
//! right, such as stopping the program it runs. Anything else that goes wrong is an event.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// Called from the work's thread when there is something for the interface to read, so that a window
/// that waits for the system's events draws a frame.
pub const Wake = *const fn () void;

/// A job whose work sends `Event`s, and takes `Answer`s to its questions: `void` where it asks none.
pub fn Job(comptime Event: type, comptime Answer: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        io: Io,
        wake: ?Wake,
        memory: std.heap.ArenaAllocator,
        /// Guards what follows, up to `running`.
        mutex: Io.Mutex = .init,
        answered: Io.Condition = .init,
        events: std.ArrayList(Event) = .empty,
        /// How many of `events` the interface has read.
        read: usize = 0,
        given: ?Answer = null,
        finished: bool = false,
        canceled: std.atomic.Value(bool) = .init(false),
        // Only the interface's thread uses these two.
        running: ?Io.Future(void) = null,
        /// The task that stops the work, since that waits for the work to end.
        stopping: ?Io.Future(void) = null,

        /// A job that hasn't started. It stays where it is in memory until `destroy`.
        pub fn create(gpa: Allocator, io: Io, wake: ?Wake) Allocator.Error!*Self {
            const job = try gpa.create(Self);
            job.* = .{ .gpa = gpa, .io = io, .wake = wake, .memory = .init(gpa) };
            return job;
        }

        /// Stops the work if it runs, waits for it to end, and frees the job and all its events.
        pub fn destroy(job: *Self) void {
            job.canceled.store(true, .release);
            if (job.stopping) |*stopping| {
                stopping.await(job.io);
            } else if (job.running) |*running| running.cancel(job.io);
            job.events.deinit(job.gpa);
            job.memory.deinit();
            job.gpa.destroy(job);
        }

        // What the interface calls.

        /// Runs `work` on a thread of its own, with the job then `args`. What `args` point at must
        /// live until the job is over. A job runs once, and one that was cancelled first ends at once.
        pub fn start(job: *Self, comptime work: anytype, args: anytype) Io.ConcurrentError!void {
            std.debug.assert(job.running == null);
            const Task = struct {
                fn run(self: *Self, given: @TypeOf(args)) void {
                    // A cancelled job ends as any other does: `isCanceled` tells them apart.
                    if (!self.isCanceled()) @as(Io.Cancelable!void, @call(.auto, work, .{self} ++ given)) catch {};
                    self.mutex.lockUncancelable(self.io);
                    self.finished = true;
                    self.mutex.unlock(self.io);
                    if (self.wake) |wake| wake();
                }
            };
            job.running = try job.io.concurrent(Task.run, .{ job, args });
        }

        /// The next event the work sent, or null when there is none yet, or no more.
        pub fn next(job: *Self) ?Event {
            job.mutex.lockUncancelable(job.io);
            defer job.mutex.unlock(job.io);
            if (job.read == job.events.items.len) return null;
            defer {
                job.read += 1;
                if (job.read == job.events.items.len) {
                    job.events.clearRetainingCapacity();
                    job.read = 0;
                }
            }
            return job.events.items[job.read];
        }

        /// Whether the work has ended and every event it sent was read.
        pub fn isOver(job: *Self) bool {
            job.mutex.lockUncancelable(job.io);
            defer job.mutex.unlock(job.io);
            return job.finished and job.read == job.events.items.len;
        }

        /// Answers the question the work asked with `ask`.
        pub fn answer(job: *Self, value: Answer) void {
            job.mutex.lockUncancelable(job.io);
            defer job.mutex.unlock(job.io);
            job.given = value;
            job.answered.signal(job.io);
        }

        /// Asks the work to stop, and returns at once. The job is over once the work has stopped.
        pub fn cancel(job: *Self) void {
            if (job.canceled.swap(true, .acq_rel)) return;
            const Task = struct {
                fn stop(self: *Self) void {
                    self.running.?.cancel(self.io);
                }
            };
            if (job.running == null) return;
            // Without a thread to stop it from, the work still stops at its next call to the job.
            job.stopping = job.io.concurrent(Task.stop, .{job}) catch null;
        }

        pub fn isCanceled(job: *const Self) bool {
            return job.canceled.load(.acquire);
        }

        // What the work calls.

        /// Memory for what the events point at, freed with the job.
        pub fn arena(job: *Self) Allocator {
            return job.memory.allocator();
        }

        /// Returns `error.Canceled` once the job is cancelled: for work that computes at length
        /// without waiting for the system.
        pub fn check(job: *const Self) Io.Cancelable!void {
            if (job.isCanceled()) return error.Canceled;
        }

        /// Sends `event` to the interface.
        pub fn send(job: *Self, event: Event) Io.Cancelable!void {
            try job.check();
            job.sendLast(event);
        }

        /// Sends `event` even from a cancelled job, such as what was left behind.
        pub fn sendLast(job: *Self, event: Event) void {
            {
                job.mutex.lockUncancelable(job.io);
                defer job.mutex.unlock(job.io);
                job.events.append(job.gpa, event) catch @panic("out of memory");
            }
            if (job.wake) |wake| wake();
        }

        /// Sends `question` and waits for the interface's answer to it.
        pub fn ask(job: *Self, question: Event) Io.Cancelable!Answer {
            job.mutex.lockUncancelable(job.io);
            job.given = null;
            job.mutex.unlock(job.io);
            try job.send(question);
            job.mutex.lockUncancelable(job.io);
            defer job.mutex.unlock(job.io);
            while (true) {
                try job.check();
                if (job.given) |given| return given;
                try job.answered.wait(job.io, &job.mutex);
            }
        }
    };
}

const testing = std.testing;

const TestEvent = union(enum) { step: []const u8, progress: u32, ask_disc: u32, got: u32, stopped };
const TestJob = Job(TestEvent, u32);

/// Waits for the job's next event, as a frame would find it.
fn waitNext(job: *TestJob) !?TestEvent {
    const started: Io.Timestamp = .now(testing.io, .awake);
    while (started.untilNow(testing.io, .awake).toSeconds() < 10) {
        if (job.next()) |event| return event;
        if (job.isOver()) return null;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestTimedOut;
}

fn waitOver(job: *TestJob) !void {
    while (try waitNext(job)) |_| {}
}

test "events arrive in order, then the job is over" {
    const work = struct {
        fn run(job: *TestJob, count: u32) Io.Cancelable!void {
            try job.send(.{ .step = "copying" });
            for (0..count) |index| try job.send(.{ .progress = @intCast(index) });
        }
    };
    const job: *TestJob = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try testing.expect(!job.isOver());
    try job.start(work.run, .{3});
    try testing.expectEqualStrings("copying", (try waitNext(job)).?.step);
    for (0..3) |index| try testing.expectEqual(index, (try waitNext(job)).?.progress);
    try testing.expectEqual(null, try waitNext(job));
    try testing.expect(job.isOver());
}

test "text made by the work lives as long as the job" {
    const work = struct {
        fn run(job: *TestJob) Io.Cancelable!void {
            const text = std.fmt.allocPrint(job.arena(), "file {d}", .{7}) catch return;
            try job.send(.{ .step = text });
        }
    };
    const job: *TestJob = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(work.run, .{});
    const event = (try waitNext(job)).?;
    try waitOver(job);
    try testing.expectEqualStrings("file 7", event.step);
}

test "a question waits for its answer" {
    const work = struct {
        fn run(job: *TestJob) Io.Cancelable!void {
            try job.send(.{ .got = try job.ask(.{ .ask_disc = 2 }) });
            try job.send(.{ .got = try job.ask(.{ .ask_disc = 3 }) });
        }
    };
    const job: *TestJob = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(work.run, .{});
    try testing.expectEqual(2, (try waitNext(job)).?.ask_disc);
    try testing.expect(!job.isOver());
    job.answer(20);
    try testing.expectEqual(20, (try waitNext(job)).?.got);
    try testing.expectEqual(3, (try waitNext(job)).?.ask_disc);
    job.answer(30);
    try testing.expectEqual(30, (try waitNext(job)).?.got);
    try waitOver(job);
}

test "cancelling stops work that is waiting for the system" {
    const work = struct {
        fn run(job: *TestJob) Io.Cancelable!void {
            try job.send(.{ .step = "waiting" });
            job.io.sleep(.fromSeconds(3600), .awake) catch |err| {
                job.sendLast(.stopped);
                return err;
            };
        }
    };
    const job: *TestJob = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(work.run, .{});
    try testing.expectEqualStrings("waiting", (try waitNext(job)).?.step);
    job.cancel();
    job.cancel();
    try testing.expect(job.isCanceled());
    try testing.expectEqual(TestEvent.stopped, (try waitNext(job)).?);
    try waitOver(job);
}

test "cancelling stops work that is waiting for an answer" {
    const work = struct {
        fn run(job: *TestJob) Io.Cancelable!void {
            _ = try job.ask(.{ .ask_disc = 2 });
            job.sendLast(.{ .got = 0 });
        }
    };
    const job: *TestJob = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(work.run, .{});
    try testing.expectEqual(2, (try waitNext(job)).?.ask_disc);
    job.cancel();
    try testing.expectEqual(null, try waitNext(job));
}

test "cancelling stops work that only computes, where it asks" {
    const work = struct {
        fn run(job: *TestJob) Io.Cancelable!void {
            try job.send(.{ .step = "computing" });
            while (true) try job.check();
        }
    };
    const job: *TestJob = try .create(testing.allocator, testing.io, null);
    defer job.destroy();
    try job.start(work.run, .{});
    _ = try waitNext(job);
    job.cancel();
    try waitOver(job);
}

test "destroying a job stops its work first" {
    const work = struct {
        fn run(job: *TestJob, stopped: *bool) Io.Cancelable!void {
            defer stopped.* = true;
            try job.send(.{ .step = "waiting" });
            try job.io.sleep(.fromSeconds(3600), .awake);
        }
    };
    var stopped = false;
    const job: *TestJob = try .create(testing.allocator, testing.io, null);
    try job.start(work.run, .{&stopped});
    _ = try waitNext(job);
    job.destroy();
    try testing.expect(stopped);

    // One that never started, and one cancelled before it did.
    (try TestJob.create(testing.allocator, testing.io, null)).destroy();
    const early: *TestJob = try .create(testing.allocator, testing.io, null);
    defer early.destroy();
    early.cancel();
    try early.start(work.run, .{&stopped});
    try waitOver(early);
}

test "each event wakes the interface, and so does the end" {
    const count = struct {
        var wakes: std.atomic.Value(u32) = .init(0);
        fn wake() void {
            _ = wakes.fetchAdd(1, .monotonic);
        }
    };
    const work = struct {
        fn run(job: *TestJob) Io.Cancelable!void {
            try job.send(.{ .progress = 1 });
            try job.send(.{ .progress = 2 });
        }
    };
    const job: *TestJob = try .create(testing.allocator, testing.io, count.wake);
    try job.start(work.run, .{});
    try waitOver(job);
    job.destroy();
    try testing.expectEqual(3, count.wakes.load(.monotonic));
}
