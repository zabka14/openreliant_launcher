//! A newer version of the launcher itself: looking for it, and its page. The launcher doesn't update
//! itself, so it only says that the version is out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const DataFolder = @import("data_folder.zig").DataFolder;
const Version = @import("engines.zig").Version;
const fetch = @import("fetch.zig");
const jobs = @import("job.zig");
const releases = @import("releases.zig");
const Release = releases.Release;
const StandInNetwork = @import("stand_in_network.zig").Network;
const updates = @import("updates.zig");

/// The repository on GitHub that has the launcher and its releases: the one place that names it.
pub const repository = "zabka14/openreliant_launcher";

/// Its page, and the one where a player reports a problem with the launcher.
pub const project = "https://github.com/" ++ repository;
pub const report = project ++ "/issues/new";

/// What the launcher's files call it, beside the engines.
const id = "openreliant-launcher";

pub const OwnUpdate = struct {
    gpa: Allocator,
    memory: std.heap.ArenaAllocator,
    looking: ?*updates.Look = null,
    /// The latest release. Null when none is out, or none is known.
    release: ?Release = null,
    /// Whether GitHub answered since the launcher started: it isn't asked again.
    answered: bool = false,
    /// Why it didn't the last time.
    failed: ?anyerror = null,

    pub fn init(gpa: Allocator) OwnUpdate {
        return .{ .gpa = gpa, .memory = .init(gpa) };
    }

    pub fn deinit(own: *OwnUpdate) void {
        if (own.looking) |job| job.destroy();
        own.memory.deinit();
        own.* = undefined;
    }

    /// Asks GitHub for the latest release, once. `folder` keeps its answer for when it can't be
    /// reached.
    pub fn look(own: *OwnUpdate, io: Io, wake: ?jobs.Wake, network: fetch.Network, folder: ?DataFolder) Allocator.Error!void {
        if (own.looking != null or own.answered) return;
        const job: *updates.Look = try .create(own.gpa, io, wake);
        errdefer job.destroy();
        job.start(updates.look, .{updates.Question{
            .network = network,
            .repository = repository,
            .prereleases = false,
            .kept = if (folder) |place| try updates.Question.keptIn(job.arena(), place, id, false) else null,
        }}) catch |err| {
            own.failed = err;
            return job.destroy();
        };
        own.looking = job;
    }

    /// Takes in what was found since the last call.
    pub fn update(own: *OwnUpdate) Allocator.Error!void {
        const job = own.looking orelse return;
        while (job.next()) |found| {
            own.failed = found.failed;
            if (found.failed == null) own.answered = true;
            own.release = null;
            _ = own.memory.reset(.retain_capacity);
            if (found.release) |release| own.release = try release.dupe(own.memory.allocator());
        }
        if (!job.isOver()) return;
        job.destroy();
        own.looking = null;
    }

    /// The release, when it is newer than the launcher in `version`. Its page can be opened.
    pub fn newer(own: *const OwnUpdate, version: []const u8) ?Newer {
        const release = &(own.release orelse return null);
        const current = Version.parse(version) catch return null;
        if (release.version.order(current) != .gt) return null;
        return .{ .version = release.version, .page = release.pageOf(repository) orelse return null };
    }

    pub const Newer = struct { version: Version, page: []const u8 };
};

const testing = std.testing;

/// Where GitHub gives the launcher's latest release.
pub const test_address = "https://api.github.com/repos/" ++ repository ++ "/releases/latest";

/// GitHub's answer when `version` is the latest.
pub fn testAnswer(comptime version: []const u8) []const u8 {
    return "{\"tag_name\":\"v" ++ version ++ "\",\"html_url\":\"" ++ project ++ "/releases/tag/v" ++ version ++ "\"}";
}

fn finish(own: *OwnUpdate) !void {
    for (0..2000) |_| {
        try own.update();
        if (own.looking == null) return;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.TestTimedOut;
}

test "a newer launcher is told with its page, and GitHub is asked once" {
    var network: StandInNetwork = .init();
    defer network.deinit();
    try network.put(test_address, .{ .bytes = testAnswer("0.2.0") });
    var own: OwnUpdate = .init(testing.allocator);
    defer own.deinit();
    for (0..2) |_| {
        try own.look(testing.io, null, network.network(), null);
        try finish(&own);
    }
    try testing.expectEqual(1, network.asked.items.len);
    const newer = own.newer("0.1.0").?;
    try testing.expectFmt("0.2.0", "{f}", .{newer.version});
    try testing.expectEqualStrings(project ++ "/releases/tag/v0.2.0", newer.page);
    for ([_][]const u8{ "0.2.0", "0.3.0", "a build" }) |version| try testing.expectEqual(null, own.newer(version));
}

test "no release out is nothing wrong, and no network says why" {
    var network: StandInNetwork = .init();
    defer network.deinit();
    var own: OwnUpdate = .init(testing.allocator);
    defer own.deinit();
    try network.put(test_address, .{ .fails = error.NoNetwork });
    try own.look(testing.io, null, network.network(), null);
    try finish(&own);
    try testing.expectEqual(error.NoNetwork, own.failed.?);
    // GitHub's answer for a repository without a release. It can be asked again after a failure.
    try network.put(test_address, .{ .fails = error.NotFound });
    try own.look(testing.io, null, network.network(), null);
    try finish(&own);
    try testing.expectEqual(null, own.failed);
    try testing.expect(own.answered);
    try testing.expectEqual(null, own.newer("0.1.0"));
}

test "a page elsewhere is never told" {
    var network: StandInNetwork = .init();
    defer network.deinit();
    try network.put(test_address, .{ .bytes = "{\"tag_name\":\"v9.0.0\",\"html_url\":\"https://example.com/releases/\"}" });
    var own: OwnUpdate = .init(testing.allocator);
    defer own.deinit();
    try own.look(testing.io, null, network.network(), null);
    try finish(&own);
    try testing.expectEqual(null, own.newer("0.1.0"));
}
