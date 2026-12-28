//! The game's discs that are in the machine's drives. The platform says where discs are mounted
//! (`Mounted`), and the game says what each one is. The looking runs apart from the interface, for as
//! long as `update` is told that somebody wants to know, and holds nothing open between two looks.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const contract = @import("game.zig");
const Game = contract.Game;
const jobs = @import("job.zig");
const stand_in = @import("stand_in.zig");

/// A place where the system shows a disc.
pub const Place = struct {
    /// The folder that shows the disc's files, such as a drive's root.
    path: []const u8,
    /// A number that another disc in the same drive doesn't have.
    disc: u64,
    /// Whether the system shows the disc's files at `path`. A disc that the system hasn't mounted
    /// has the drive's device there, which isn't read.
    mounted: bool = true,
};

/// How the platform tells where discs are. A drive without a disc isn't in the list. The list is asked
/// for every few seconds, on another thread than the interface's.
pub const Mounted = struct {
    context: ?*anyopaque = null,
    listFn: *const fn (context: ?*anyopaque, arena: Allocator, io: Io) contract.InspectError![]const Place,

    fn list(mounted: Mounted, arena: Allocator, io: Io) contract.InspectError![]const Place {
        return mounted.listFn(mounted.context, arena, io);
    }
};

/// A disc in a drive which is the game's, which can't be read, or which the system hasn't mounted.
pub const Drive = struct {
    path: []const u8,
    found: union(enum) { medium: contract.Medium.Found, unreadable: anyerror, unmounted },

    /// Whether it holds the medium at this place in the game's `media`, from a release that the
    /// installer takes.
    pub fn holds(drive: Drive, medium: usize) bool {
        return switch (drive.found) {
            .medium => |found| found.medium == medium and found.edition != .unknown,
            .unreadable, .unmounted => false,
        };
    }
};

/// Sends the drives after its first look, and each time they changed.
const Look = jobs.Job([]const Drive, void);

/// How long to wait between two looks.
const interval: Io.Duration = .fromSeconds(2);
/// How many looks a disc that can't be read gets. It may still be spinning up.
const tries = 3;

pub const Drives = struct {
    gpa: Allocator,
    io: Io,
    wake: ?jobs.Wake,
    game: *const Game,
    /// The program sets it. Without it there are no drives.
    mounted: ?Mounted = null,
    /// Its memory holds what `found` points at.
    job: ?*Look = null,
    /// The job that was stopped, until it has ended.
    leaving: ?*Look = null,
    /// What the drives hold. Null until the first look is over, and while nobody looks.
    found: ?[]const Drive = null,

    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake, game: *const Game) Drives {
        return .{ .gpa = gpa, .io = io, .wake = wake, .game = game };
    }

    pub fn deinit(drives: *Drives) void {
        if (drives.job) |job| job.destroy();
        if (drives.leaving) |job| job.destroy();
        drives.* = undefined;
    }

    /// Looks for as long as it is `wanted`, and forgets what it found when it isn't. Returns whether
    /// `found` is new.
    pub fn update(drives: *Drives, wanted: bool) Allocator.Error!bool {
        if (drives.leaving) |job| {
            while (job.next()) |_| {}
            if (job.isOver()) {
                job.destroy();
                drives.leaving = null;
            }
        }
        if (!wanted) {
            const job = drives.job orelse return false;
            // A drive may take long to answer, which the interface doesn't wait for.
            job.cancel();
            drives.leaving = job;
            drives.job = null;
            drives.found = null;
            return true;
        }
        if (drives.job == null) try drives.start();
        const job = drives.job orelse return false;
        var news = false;
        while (job.next()) |found| {
            drives.found = found;
            news = true;
        }
        return news;
    }

    /// Whether nothing reads the drives any more.
    pub fn isStopped(drives: *const Drives) bool {
        return drives.job == null and drives.leaving == null;
    }

    /// The path of the drive that holds the medium at this place in the game's `media`.
    pub fn pathOf(drives: *const Drives, medium: usize) ?[]const u8 {
        for (drives.found orelse return null) |drive| if (drive.holds(medium)) return drive.path;
        return null;
    }

    fn start(drives: *Drives) Allocator.Error!void {
        const mounted = drives.mounted orelse return;
        // Two would read the same drives.
        if (drives.leaving != null) return;
        const job: *Look = try .create(drives.gpa, drives.io, drives.wake);
        job.start(watch, .{ drives.game, mounted }) catch return job.destroy();
        drives.job = job;
    }
};

/// A place that was looked at.
const Known = struct {
    place: Place,
    found: contract.Inspection,
    looks: usize = 1,

    fn isSettled(known: Known) bool {
        return known.found != .unreadable or known.looks >= tries;
    }
};

fn watch(job: *Look, game: *const Game, mounted: Mounted) Io.Cancelable!void {
    var memory: std.heap.ArenaAllocator = .init(job.gpa);
    defer memory.deinit();
    var known: ?[]const Known = null;
    while (true) : (try job.io.sleep(interval, .awake)) {
        // The system tells of a cancel once, which may have been lost while something was read.
        try job.check();
        _ = memory.reset(.retain_capacity);
        look(job, game, mounted, memory.allocator(), &known) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            // There may be room at the next look.
            error.OutOfMemory => {},
        };
    }
}

/// Looks at each disc that is new since `known`, and sends them all when something changed. `arena`
/// is for this look alone.
fn look(job: *Look, game: *const Game, mounted: Mounted, arena: Allocator, known: *?[]const Known) contract.InspectError!void {
    const places = try mounted.list(arena, job.io);
    const before = known.* orelse &.{};
    if (known.* != null and isSame(before, places)) return;
    // What stays belongs to the job, which is only given more when a disc changed.
    const all = try job.arena().alloc(Known, places.len);
    for (all, places) |*now, place| {
        const old: ?Known = for (before) |one| {
            if (isPlace(one.place, place)) break one;
        } else null;
        if (old) |one| if (one.isSettled()) {
            now.* = one;
            continue;
        };
        const path = try job.arena().dupe(u8, place.path);
        now.* = .{
            .place = .{ .path = path, .disc = place.disc, .mounted = place.mounted },
            // A disc's files are read without the engine's tools.
            .found = if (place.mounted) try game.inspect(job.arena(), job.io, path, null) else .no_folder,
            .looks = if (old) |one| one.looks + 1 else 1,
        };
    }
    var found: std.ArrayList(Drive) = .empty;
    for (all) |one| if (!one.place.mounted) {
        try found.append(job.arena(), .{ .path = one.place.path, .found = .unmounted });
    } else switch (one.found) {
        .medium => |medium| try found.append(job.arena(), .{ .path = one.place.path, .found = .{ .medium = medium } }),
        .unreadable => |err| if (one.isSettled()) try found.append(job.arena(), .{ .path = one.place.path, .found = .{ .unreadable = err } }),
        // A disc of something else.
        .installed, .missing, .no_folder, .nothing => {},
    };
    try job.send(found.items);
    known.* = all;
}

fn isPlace(one: Place, other: Place) bool {
    return one.disc == other.disc and one.mounted == other.mounted and std.mem.eql(u8, one.path, other.path);
}

fn isSame(known: []const Known, places: []const Place) bool {
    if (known.len != places.len) return false;
    for (known, places) |one, place| if (!isPlace(one.place, place) or !one.isSettled()) return false;
    return true;
}

fn waitNews(drives: *Drives) ![]const Drive {
    for (0..2000) |_| {
        if (try drives.update(true)) return drives.found.?;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

fn waitStopped(drives: *Drives) !void {
    for (0..2000) |_| {
        _ = try drives.update(false);
        if (drives.isStopped()) return;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "the drives that hold a disc of the game are found, and again when a disc changes" {
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    try fake.insert("d", "disc 1");
    try fake.insert("e", "a letter");
    var drives: Drives = .init(testing.allocator, testing.io, null, &stand_in.game);
    defer drives.deinit();
    drives.mounted = fake.mounted();
    try testing.expect(!try drives.update(false));
    try testing.expectEqual(null, drives.found);

    var found = try waitNews(&drives);
    try testing.expectEqual(1, found.len);
    try testing.expectEqualStrings("d", std.fs.path.basename(drives.pathOf(0).?));
    try testing.expectEqualStrings("First release", found[0].found.medium.edition.known.name);

    // Another disc in the same drive.
    try fake.insert("d", "disc 2");
    found = try waitNews(&drives);
    try testing.expectEqual(null, drives.pathOf(0));
    try testing.expectEqualStrings("d", std.fs.path.basename(drives.pathOf(1).?));

    try fake.eject("d");
    found = try waitNews(&drives);
    try testing.expectEqual(0, found.len);
}

test "a disc is read once, and nothing is read when nobody wants to know" {
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    try fake.insert("d", "disc 1");
    var drives: Drives = .init(testing.allocator, testing.io, null, &stand_in.game);
    defer drives.deinit();
    drives.mounted = fake.mounted();
    _ = try waitNews(&drives);
    const started: Io.Timestamp = .now(testing.io, .awake);
    while (started.untilNow(testing.io, .awake).toMilliseconds() < 2500) {
        try testing.expect(!try drives.update(true));
        try testing.io.sleep(.fromMilliseconds(20), .awake);
    }
    // One look at the start, and one 2 seconds later.
    try testing.expectEqual(2, fake.lists.load(.monotonic));

    try testing.expect(try drives.update(false));
    try testing.expectEqual(null, drives.found);
    try waitStopped(&drives);
    const lists = fake.lists.load(.monotonic);
    try testing.io.sleep(.fromMilliseconds(2200), .awake);
    try testing.expectEqual(lists, fake.lists.load(.monotonic));
}

test "the looking stops even when what reads the drives loses the cancel" {
    const Deaf = struct {
        looks: std.atomic.Value(usize) = .init(0),

        fn list(context: ?*anyopaque, _: Allocator, io: Io) contract.InspectError![]const Place {
            const deaf: *@This() = @ptrCast(@alignCast(context.?));
            // The first look finds nothing, and the next ones nothing new, so that nothing is sent.
            if (deaf.looks.fetchAdd(1, .monotonic) > 0) io.sleep(.fromSeconds(60), .awake) catch {};
            return &.{};
        }
    };
    var deaf: Deaf = .{};
    var drives: Drives = .init(testing.allocator, testing.io, null, &stand_in.game);
    defer drives.deinit();
    drives.mounted = .{ .context = &deaf, .listFn = Deaf.list };
    _ = try waitNews(&drives);
    for (0..2000) |_| {
        if (deaf.looks.load(.monotonic) > 1) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    } else return error.TestTimedOut;
    try waitStopped(&drives);
}

test "a drive that takes long to answer holds nothing back" {
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    try fake.insert("d", stand_in.disc_waits);
    var drives: Drives = .init(testing.allocator, testing.io, null, &stand_in.game);
    defer drives.deinit();
    drives.mounted = fake.mounted();
    const started: Io.Timestamp = .now(testing.io, .awake);
    _ = try drives.update(true);
    while (fake.lists.load(.monotonic) == 0) try testing.io.sleep(.fromMilliseconds(5), .awake);
    try testing.expect(!try drives.update(true));
    try testing.expectEqual(null, drives.found);
    _ = try drives.update(false);
    try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 5);
    try waitStopped(&drives);
}

test "a disc that the system hasn't mounted is told, and not read" {
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    try fake.insert("d", "disc 1");
    fake.unmounted = true;
    var drives: Drives = .init(testing.allocator, testing.io, null, &stand_in.game);
    defer drives.deinit();
    drives.mounted = fake.mounted();
    const found = try waitNews(&drives);
    try testing.expectEqual(2, found.len);
    try testing.expectEqualStrings(stand_in.unmounted_device, found[1].path);
    try testing.expectEqual(.unmounted, std.meta.activeTag(found[1].found));
    try testing.expect(!found[1].holds(0));
    try testing.expectEqualStrings("d", std.fs.path.basename(drives.pathOf(0).?));
}

test "a disc that can't be read is said to be, after a few tries" {
    var fake: stand_in.Drives = try .init();
    defer fake.deinit();
    try fake.insert("d", stand_in.disc_scratched);
    var drives: Drives = .init(testing.allocator, testing.io, null, &stand_in.game);
    defer drives.deinit();
    drives.mounted = fake.mounted();
    try testing.expectEqual(0, (try waitNews(&drives)).len);
    for (0..tries) |_| {
        const found = try waitNews(&drives);
        if (found.len == 0) continue;
        try testing.expectEqual(error.InputOutput, found[0].found.unreadable);
        break;
    } else return error.TestExpectedDrive;
}
