//! One launcher at a time on a data folder. The launcher holds a file of the folder while it runs
//! (`held.zig`), so a launcher that crashed doesn't keep the next one out, and two launchers with
//! different folders don't meet. One that starts while another runs asks it to show its window, by
//! making a file that the other one looks for and takes away.

const std = @import("std");
const Io = std.Io;

const Entry = @import("data_folder.zig").Entry;
const held = @import("held.zig");
const Pace = @import("pace.zig").Pace;

const lock_name = Entry.lock.name();
const call_name = Entry.call.name();

/// How often a launcher that starts looks whether the other one answered.
const answer_poll: Io.Duration = .fromMilliseconds(50);

/// The launcher's hold on its data folder.
pub const Instance = struct {
    io: Io,
    folder: Io.Dir,
    lock: Io.File,
    pace: Pace = .{},

    /// Lets another launcher have the folder.
    pub fn leave(instance: *Instance) void {
        instance.lock.close(instance.io);
        instance.folder.close(instance.io);
        instance.* = undefined;
    }

    /// Whether another start of the launcher asked for this one's window since the last call. Made
    /// to be called at each frame.
    pub fn called(instance: *Instance) bool {
        if (!instance.pace.due(instance.io)) return false;
        instance.folder.deleteFile(instance.io, call_name) catch return false;
        return true;
    }

    /// Takes the data folder at `path`, made if it isn't there, or calls the launcher that has it and
    /// waits for its answer for up to `patience`. The folder is taken when the other launcher ends in
    /// the meantime, as one that is closing does.
    pub fn enter(io: Io, path: []const u8, patience: Io.Duration) !Entered {
        const folder = try Io.Dir.cwd().createDirPathOpen(io, path, .{});
        errdefer folder.close(io);
        const started: Io.Timestamp = .now(io, .awake);
        var asked = false;
        while (true) {
            if (held.take(io, folder, lock_name)) |lock| {
                return .{ .alone = .{ .io = io, .folder = folder, .lock = lock } };
            } else |err| if (err != error.Held) return err;

            if (!asked) {
                (try folder.createFile(io, call_name, .{})).close(io);
                asked = true;
            } else if (!isThere(io, folder)) {
                folder.close(io);
                return .called;
            } else if (started.untilNow(io, .awake).nanoseconds >= patience.nanoseconds) {
                folder.deleteFile(io, call_name) catch {};
                folder.close(io);
                return .silent;
            }
            try io.sleep(answer_poll, .awake);
        }
    }
};

pub const Entered = union(enum) {
    /// This launcher is the only one on the folder.
    alone: Instance,
    /// Another one runs, and shows its window.
    called,
    /// Another one runs, and didn't answer.
    silent,
};

fn isThere(io: Io, folder: Io.Dir) bool {
    return if (folder.access(io, call_name, .{})) |_| true else |err| err != error.FileNotFound;
}

const testing = std.testing;

const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,

    fn init() Fixture {
        return .{ .memory = .init(testing.allocator), .tmp = testing.tmpDir(.{}) };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        return std.fs.path.join(fixture.memory.allocator(), &.{ ".zig-cache", "tmp", &fixture.tmp.sub_path, name });
    }
};

/// Waits for another start to call `instance`, as its frames would.
fn waitCall(instance: *Instance) !void {
    for (0..200) |_| {
        if (instance.called()) return;
        try testing.io.sleep(.fromMilliseconds(20), .awake);
    }
    return error.TestTimedOut;
}

test "a second start on the same folder calls the first" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    const path = try fixture.path("data");
    var first = (try Instance.enter(testing.io, path, .zero)).alone;
    defer first.leave();
    try testing.expect(!first.called());
    var second = try testing.io.concurrent(Instance.enter, .{ testing.io, path, .fromSeconds(10) });
    defer if (second.cancel(testing.io)) |_| {} else |_| {};
    try waitCall(&first);
    try testing.expectEqual(Entered.called, try second.await(testing.io));
    // Once for each start.
    first.pace = .{};
    try testing.expect(!first.called());

    // A folder of its own.
    var other = (try Instance.enter(testing.io, try fixture.path("other"), .zero)).alone;
    other.leave();
}

test "a launcher that doesn't answer keeps the folder, and its call is taken back" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    const path = try fixture.path("data");
    var first = (try Instance.enter(testing.io, path, .zero)).alone;
    defer first.leave();
    try testing.expectEqual(Entered.silent, try Instance.enter(testing.io, path, .fromMilliseconds(100)));
    try testing.expect(!first.called());
}

test "a launcher that starts as the other one closes takes its place" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    const path = try fixture.path("data");
    var first = (try Instance.enter(testing.io, path, .zero)).alone;
    var second = try testing.io.concurrent(Instance.enter, .{ testing.io, path, .fromSeconds(10) });
    try testing.io.sleep(.fromMilliseconds(100), .awake);
    first.leave();
    var entered = (try second.await(testing.io)).alone;
    entered.leave();
}
