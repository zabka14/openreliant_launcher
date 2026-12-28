//! Getting an engine from its releases: the latest one is looked for, its archive for this machine
//! is fetched and checked against the release's checksums, and the store takes it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Sha256 = std.crypto.hash.sha2.Sha256;

const Engine = @import("engines.zig").Engine;
const Version = @import("engines.zig").Version;
const fetch = @import("fetch.zig");
const jobs = @import("job.zig");
const Problem = @import("problem.zig").Problem;
const releases = @import("releases.zig");
const stand_in = @import("stand_in.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;
const store_file = @import("store.zig");
const updates = @import("updates.zig");
const Store = store_file.Store;

/// An engine on its way. Another job may use the store meanwhile.
pub const Download = jobs.Job(Event, void);

pub const Event = union(enum) {
    step: Step,
    progress: Progress,
    /// What GitHub answered, where it had to be asked. Null when no release is out.
    found: ?releases.Release,
    /// The last event, unless the job is cancelled: how it went.
    added: store_file.Added,
    failed: Problem,
};

pub const Step = union(enum) {
    /// Asking for the latest release.
    looking,
    downloading: Version,
    /// Checking the archive, unpacking it, and asking the program for its version.
    unpacking: Version,
};

/// How much of the archive has come, in bytes.
pub const Progress = struct { received: u64, total: u64 };

pub const Order = struct {
    network: fetch.Network,
    engine: *const Engine,
    target: releases.Target = .host,
    store: Store,
    /// Whether a pre-release will do.
    prereleases: bool = false,
    /// The release to get, when it is known: GitHub is asked otherwise.
    release: ?releases.Release = null,
    /// The version to get in place of the latest one, when `release` is null.
    version: ?Version = null,
    /// The file that keeps GitHub's answer.
    kept: ?[]const u8 = null,
};

/// A line for each archive is all it holds.
pub const longest_checksums = 64 * 1024;

/// The work of a `Download`.
pub fn run(job: *Download, order: Order) Io.Cancelable!void {
    const last = get(job, order) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => Event{ .failed = .{ .download_failed = err } },
    };
    try job.send(last);
}

fn get(job: *Download, order: Order) !Event {
    const arena = job.arena();
    const io = job.io;
    const engine = order.engine;
    const release = order.release orelse asked: {
        try job.send(.{ .step = .looking });
        if (order.version) |version| break :asked try updates.askFor(arena, order.network, engine, version) orelse
            return .{ .failed = .{ .release_gone = version } };
        const found = try updates.ask(arena, io, .{ .network = order.network, .repository = engine.repository, .prereleases = order.prereleases, .kept = order.kept });
        try job.send(.{ .found = found });
        break :asked found orelse return .{ .failed = .no_release };
    };
    if (!engine.supports(release.version)) return .{ .failed = .{ .release_too_old = release.version } };
    const archive = try release.archive(arena, engine, order.target) orelse return .{ .failed = .{ .release_unready = release.version } };
    const checksums = try release.checksums(arena, engine) orelse return .{ .failed = .{ .release_unready = release.version } };

    try job.send(.{ .step = .{ .downloading = release.version } });
    try job.send(.{ .progress = .{ .received = 0, .total = archive.size } });
    const list = try order.network.read(arena, .{ .url = checksums.url, .limit = longest_checksums });
    const expected = releases.digestIn(list, archive.name) orelse return .{ .failed = .{ .release_unready = release.version } };

    try store_file.Workspace.clear(io, order.store);
    var work: store_file.Workspace = try .open(arena, io, order.store);
    defer work.delete(io);
    try order.network.download(io, .{
        .url = archive.url,
        .limit = archive.size,
        .progress = .{ .context = job, .report = tell },
    }, work.dir, archive.name);

    try job.send(.{ .step = .{ .unpacking = release.version } });
    const file = try work.dir.openFile(io, archive.name, .{});
    defer file.close(io);
    // Deleted with the folder it is in.
    if (!std.mem.eql(u8, &try digestOf(io, file), &expected)) return .{ .failed = .{ .digest_wrong = archive.name } };
    return switch (try store_file.add(arena, io, order.store, engine, order.target, file)) {
        .added => |added| .{ .added = added },
        .refused => |refusal| .{ .failed = .{ .archive_refused = .{ .file = archive.name, .why = refusal, .needed = order.target } } },
    };
}

fn tell(context: *anyopaque, received: u64, total: ?u64) Io.Cancelable!void {
    const job: *Download = @ptrCast(@alignCast(context));
    try job.send(.{ .progress = .{ .received = received, .total = total orelse 0 } });
}

/// The SHA-256 digest of all that `file` holds.
pub fn digestOf(io: Io, file: Io.File) Io.File.Reader.Error!releases.Digest {
    var buffer: [64 * 1024]u8 = undefined;
    var in = file.reader(io, &.{});
    var hash: Sha256 = .init(.{});
    while (true) {
        const read = in.interface.readSliceShort(&buffer) catch return in.err.?;
        hash.update(buffer[0..read]);
        if (read < buffer.len) return hash.finalResult();
    }
}

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    network: StandInNetwork,
    job: *Download,
    store: Store,
    steps: std.ArrayList(std.meta.Tag(Step)) = .empty,
    progress: ?Progress = null,
    asked: bool = false,

    fn create() !*Fixture {
        const fixture = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(fixture);
        fixture.* = .{ .tmp = testing.tmpDir(.{}), .network = .init(), .job = undefined, .store = undefined };
        errdefer fixture.tmp.cleanup();
        errdefer fixture.network.deinit();
        // A full path, as the program gives: an engine is started from its own folder.
        const data = try fixture.tmp.dir.realPathFileAlloc(testing.io, ".", fixture.network.arena());
        fixture.store = try .in(.{ .path = data }, fixture.network.arena());
        fixture.job = try .create(testing.allocator, testing.io, null);
        return fixture;
    }

    fn destroy(fixture: *Fixture) void {
        fixture.job.destroy();
        fixture.network.deinit();
        fixture.tmp.cleanup();
        testing.allocator.destroy(fixture);
    }

    fn start(fixture: *Fixture, prereleases: bool) !void {
        try fixture.job.start(run, .{Order{
            .network = fixture.network.network(),
            .engine = &stand_in.engine,
            .store = fixture.store,
            .prereleases = prereleases,
        }});
    }

    /// The last event, or null when the job was cancelled.
    fn finish(fixture: *Fixture) !?Event {
        var last: ?Event = null;
        for (0..4000) |_| {
            while (fixture.job.next()) |event| switch (event) {
                .step => |step| try fixture.steps.append(fixture.network.arena(), step),
                .progress => |progress| {
                    // The size is known from the start.
                    try testing.expect(progress.total > 0);
                    fixture.progress = progress;
                },
                .found => fixture.asked = true,
                .added, .failed => last = event,
            };
            if (fixture.job.isOver()) return last;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    fn expectNothingKept(fixture: *Fixture) !void {
        for ([_][]const u8{ "downloads", "engines" }) |name| {
            try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, name, .{}));
        }
    }
};

test "the latest release is fetched, checked and put in the store" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const files = try fixture.network.publish(.{});
    // A launcher that was stopped left this.
    try fixture.tmp.dir.createDirPath(testing.io, "downloads/engine-01");
    try fixture.start(false);
    const added = (try fixture.finish()).?.added;
    try testing.expectFmt("1.1.0", "{f}", .{added.version});
    try Io.Dir.cwd().access(testing.io, added.program, .{});
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "downloads", .{}));
    try testing.expectEqualSlices(std.meta.Tag(Step), &.{ .looking, .downloading, .unpacking }, fixture.steps.items);
    try testing.expectEqual(fixture.progress.?.total, fixture.progress.?.received);
    // One request for each, and none elsewhere.
    try testing.expectEqual(3, fixture.network.asked.items.len);
    try testing.expectEqualStrings("https://api.github.com/repos/stand-in/engine/releases/latest", fixture.network.asked.items[0]);
    try testing.expectEqualStrings(files.checksums, fixture.network.asked.items[1]);
    try testing.expectEqualStrings(files.archive, fixture.network.asked.items[2]);
}

test "a release that is known is fetched without asking for it again" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    _ = try fixture.network.publish(.{});
    const arena = fixture.network.arena();
    const release = (try updates.ask(arena, testing.io, .{ .network = fixture.network.network(), .repository = stand_in.engine.repository, .prereleases = false, .kept = null })).?;
    fixture.network.asked.clearRetainingCapacity();
    try fixture.job.start(run, .{Order{ .network = fixture.network.network(), .engine = &stand_in.engine, .store = fixture.store, .release = release }});
    try testing.expectFmt("1.1.0", "{f}", .{(try fixture.finish()).?.added.version});
    try testing.expect(!fixture.asked);
    try testing.expectEqualSlices(std.meta.Tag(Step), &.{ .downloading, .unpacking }, fixture.steps.items);
    try testing.expectEqual(2, fixture.network.asked.items.len);
}

test "a pre-release is taken only when asked for" {
    for ([_]bool{ false, true }) |asked| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        _ = try fixture.network.publish(.{ .version = "1.1.0-rc.9", .prerelease = true });
        try fixture.start(asked);
        const last = (try fixture.finish()).?;
        if (asked) try testing.expectFmt("1.1.0-rc.9", "{f}", .{last.added.version}) else try testing.expect(last.failed == .no_release);
    }
}

test "one version is fetched when it is asked for, whatever the latest is" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    _ = try fixture.network.publish(.{ .version = "1.1.0-rc.9", .prerelease = true });
    _ = try fixture.network.publish(.{ .version = "1.2.0" });
    try fixture.job.start(run, .{Order{ .network = fixture.network.network(), .engine = &stand_in.engine, .store = fixture.store, .version = try .parse("1.1.0-rc.9") }});
    try testing.expectFmt("1.1.0-rc.9", "{f}", .{(try fixture.finish()).?.added.version});
    // It says nothing of the latest one.
    try testing.expect(!fixture.asked);
    try testing.expectEqualStrings("https://api.github.com/repos/stand-in/engine/releases/tags/v1.1.0-rc.9", fixture.network.asked.items[0]);
}

test "an archive whose digest isn't the release's is deleted" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    _ = try fixture.network.publish(.{ .wrong_digest = true });
    try fixture.start(false);
    try testing.expect((try fixture.finish()).?.failed == .digest_wrong);
    try fixture.expectNothingKept();
}

test "a release that is too old, or without its files yet, is said to be, and nothing is fetched" {
    for ([_]struct { StandInNetwork.Release, std.meta.Tag(Problem) }{
        .{ .{ .version = "1.0.2" }, .release_too_old },
        .{ .{ .has_archive = false }, .release_unready },
        .{ .{ .has_checksums = false }, .release_unready },
    }) |case| {
        const release, const expected = case;
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        _ = try fixture.network.publish(release);
        try fixture.start(false);
        try testing.expectEqual(expected, std.meta.activeTag((try fixture.finish()).?.failed));
        try testing.expectEqual(1, fixture.network.asked.items.len);
        try fixture.expectNothingKept();
    }
}

test "a fetch that fails says why, and leaves nothing" {
    for ([_]fetch.Error{ error.NoNetwork, error.Interrupted, error.TooManyRequests }) |err| {
        const fixture: *Fixture = try .create();
        defer fixture.destroy();
        const files = try fixture.network.publish(.{});
        const url = if (err == error.Interrupted) files.archive else "https://api.github.com/repos/stand-in/engine/releases/latest";
        try fixture.network.put(url, .{ .fails = err });
        try fixture.start(false);
        try testing.expectEqual(err, (try fixture.finish()).?.failed.download_failed);
        try fixture.expectNothingKept();
    }
}

test "cancelling stops the fetch and leaves nothing" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    const files = try fixture.network.publish(.{});
    try fixture.network.put(files.archive, .{ .stays = "the first bytes" });
    try fixture.start(false);
    try fixture.network.waiting.wait(testing.io);
    fixture.job.cancel();
    try testing.expectEqual(null, try fixture.finish());
    try testing.expectEqual(30, fixture.progress.?.total);
    try fixture.expectNothingKept();
}
