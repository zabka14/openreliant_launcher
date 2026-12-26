//! Newer versions of an engine or of the launcher: asking GitHub for the latest release, keeping its answer for when it
//! can't be reached, and what a release is to the engine that the player has.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const disk = @import("disk.zig");
const engines = @import("engines.zig");
const Engine = engines.Engine;
const Version = engines.Version;
const DataFolder = @import("data_folder.zig").DataFolder;
const fetch = @import("fetch.zig");
const jobs = @import("job.zig");
const releases = @import("releases.zig");
const Release = releases.Release;
const stand_in = @import("stand_in.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;

/// Which release is looked for, and where the answer is kept.
pub const Question = struct {
    network: fetch.Network,
    /// The repository on GitHub whose releases they are.
    repository: []const u8,
    prereleases: bool,
    /// The file that keeps GitHub's last answer. Null when the launcher keeps nothing.
    kept: ?[]const u8,

    /// Where the answer about `id` is kept. The answers for the releases and for the pre-releases are
    /// of two kinds, and kept apart.
    pub fn keptIn(arena: Allocator, folder: DataFolder, id: []const u8, prereleases: bool) Allocator.Error![]const u8 {
        const file = try std.mem.concat(arena, u8, &.{ id, if (prereleases) "-prereleases.json" else "-releases.json" });
        return std.fs.path.join(arena, &.{ try folder.join(arena, .cache), file });
    }
};

/// Asks GitHub for the newest release, and keeps its answer. Null when none is out. What it returns
/// is in `arena`.
pub fn ask(arena: Allocator, io: Io, question: Question) !?Release {
    const answer = question.network.read(arena, .{
        .url = try releases.address(arena, question.repository, question.prereleases),
        .accept = releases.media_type,
        .limit = releases.longest_answer,
    }) catch |err| return switch (err) {
        // GitHub's answer when no release is out.
        error.NotFound => null,
        else => |other| other,
    };
    const release = try releases.newest(arena, answer, question.prereleases);
    if (question.kept) |path| keep(io, path, answer) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        // It is only missed when GitHub can't be reached.
        else => std.log.warn("can't keep the answer about releases: {t}", .{err}),
    };
    return release;
}

/// Asks GitHub for the release `version` of `engine`. Null when it isn't out, or not any more. What it
/// returns is in `arena`.
pub fn askFor(arena: Allocator, network: fetch.Network, engine: *const Engine, version: Version) !?Release {
    const answer = network.read(arena, .{
        .url = try releases.addressOf(arena, engine, version),
        .accept = releases.media_type,
        .limit = releases.longest_answer,
    }) catch |err| return switch (err) {
        error.NotFound => null,
        else => |other| other,
    };
    const release = try releases.newest(arena, answer, true) orelse return null;
    return if (release.version.order(version) == .eq) release else error.BadAnswer;
}

fn keep(io: Io, path: []const u8, answer: []const u8) !void {
    var atomic = try Io.Dir.cwd().createFileAtomic(io, path, .{ .make_path = true, .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, answer);
    try atomic.replace(io);
}

/// The newest release in the answer that `ask` kept last. Null when there is none that can be read.
pub fn lastKnown(arena: Allocator, io: Io, question: Question) (Allocator.Error || Io.Cancelable)!?Release {
    const path = question.kept orelse return null;
    const answer = disk.readFile(io, Io.Dir.cwd(), path, arena, .limited(releases.longest_answer)) catch |err| return switch (err) {
        error.OutOfMemory, error.Canceled => |other| other,
        else => null,
    };
    return releases.newest(arena, answer, question.prereleases) catch |err| switch (err) {
        error.OutOfMemory => |e| e,
        error.BadAnswer => null,
    };
}

/// Looking for a newer release behind the player's back: it sends one event.
pub const Look = jobs.Job(Found, void);

pub const Found = struct {
    /// Null when there is none.
    release: ?Release,
    /// Why GitHub didn't answer. The release is then the last one known.
    failed: ?anyerror = null,
};

/// The work of a `Look`.
pub fn look(job: *Look, question: Question) Io.Cancelable!void {
    const arena = job.arena();
    const found: Found = if (ask(arena, job.io, question)) |release| .{ .release = release } else |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => .{
            .release = lastKnown(arena, job.io, question) catch |other| switch (other) {
                error.Canceled => |canceled| return canceled,
                error.OutOfMemory => null,
            },
            .failed = err,
        },
    };
    try job.send(found);
}

/// What the launcher knows of the releases since it started.
pub const News = struct {
    memory: std.heap.ArenaAllocator,
    /// With its notes made `readable`.
    release: ?Release = null,
    /// Whether it can be installed on this computer: a release can be out before its files are.
    ready: bool = false,
    /// Whether GitHub answered, and whether that was with the pre-releases: it isn't asked again.
    answered: ?bool = null,
    /// Why it didn't the last time.
    failed: ?anyerror = null,

    pub fn init(gpa: Allocator) News {
        return .{ .memory = .init(gpa) };
    }

    pub fn deinit(news: *News) void {
        news.memory.deinit();
        news.* = undefined;
    }

    /// Takes in what was found for `engine` with `prereleases`, which it copies.
    pub fn take(news: *News, engine: *const Engine, found: Found, prereleases: bool) Allocator.Error!void {
        news.failed = found.failed;
        if (found.failed == null) news.answered = prereleases;
        news.forget();
        const release = found.release orelse return;
        news.ready = engine.supports(release.version) and try release.isReady(news.memory.allocator(), engine, .host);
        var kept = release;
        kept.notes = try releases.readable(news.memory.allocator(), release.notes);
        news.release = try kept.dupe(news.memory.allocator());
    }

    /// Forgets the release, which isn't there any more.
    pub fn forget(news: *News) void {
        news.release = null;
        news.ready = false;
        _ = news.memory.reset(.retain_capacity);
    }
};

/// A release that is newer than the engine the player has.
pub const Offer = struct {
    release: Release,
    kind: Kind,
    /// The version it is newer than.
    current: Version,

    pub const Kind = enum {
        /// The launcher can install it.
        update,
        /// The player had this version or a later one, and went back.
        left,
        /// The engine isn't the launcher's to update.
        external,
    };

    /// What the release in `news` is to the player who has `installed` and went back from the version
    /// `left`. Null when it is nothing new, or can't be installed on this computer yet.
    pub fn of(news: *const News, installed: engines.Installed, left: ?Version) ?Offer {
        const release = news.release orelse return null;
        if (release.version.order(installed.version) != .gt) return null;
        if (installed.kind == .external) return .{ .release = release, .kind = .external, .current = installed.version };
        if (!news.ready) return null;
        const went_back = if (left) |version| release.version.order(version) != .gt else false;
        return .{ .release = release, .kind = if (went_back) .left else .update, .current = installed.version };
    }
};

const testing = std.testing;

/// The answer to a question about the stand-in engine, kept in a temporary folder.
const Fixture = struct {
    tmp: testing.TmpDir,
    network: StandInNetwork,

    fn create() Fixture {
        return .{ .tmp = testing.tmpDir(.{}), .network = .init() };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.network.deinit();
        fixture.tmp.cleanup();
    }

    fn question(fixture: *Fixture, prereleases: bool) !Question {
        const arena = fixture.network.arena();
        const folder: DataFolder = .{ .path = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &fixture.tmp.sub_path }) };
        return .{
            .network = fixture.network.network(),
            .repository = stand_in.engine.repository,
            .prereleases = prereleases,
            .kept = try Question.keptIn(arena, folder, stand_in.engine.id, prereleases),
        };
    }

    fn found(fixture: *Fixture, prereleases: bool) !Found {
        const job: *Look = try .create(testing.allocator, testing.io, null);
        defer job.destroy();
        try job.start(look, .{try fixture.question(prereleases)});
        for (0..2000) |_| {
            if (job.next()) |event| return .{
                .release = if (event.release) |release| try release.dupe(fixture.network.arena()) else null,
                .failed = event.failed,
            };
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }
};

test "the last answer is there when GitHub can't be reached" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    const latest = "https://api.github.com/repos/stand-in/engine/releases/latest";
    try fixture.network.put(latest, .{ .fails = error.NoNetwork });
    // Nothing is known yet.
    const nothing = try fixture.found(false);
    try testing.expectEqual(null, nothing.release);
    try testing.expectEqual(error.NoNetwork, nothing.failed.?);

    _ = try fixture.network.publish(.{ .version = "1.2.0", .notes = "New things" });
    const answered = try fixture.found(false);
    try testing.expectEqual(null, answered.failed);
    try testing.expectFmt("1.2.0", "{f}", .{answered.release.?.version});
    try testing.expectEqualStrings("New things", answered.release.?.notes);

    try fixture.network.put(latest, .{ .fails = error.TooManyRequests });
    const kept = try fixture.found(false);
    try testing.expectEqual(error.TooManyRequests, kept.failed.?);
    try testing.expectFmt("1.2.0", "{f}", .{kept.release.?.version});
    try testing.expect(try kept.release.?.isReady(fixture.network.arena(), &stand_in.engine, .host));
}

test "the answer about pre-releases is kept apart" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    _ = try fixture.network.publish(.{ .version = "1.2.0-rc.1", .prerelease = true });
    try testing.expectFmt("1.2.0-rc.1", "{f}", .{(try fixture.found(true)).release.?.version});
    // GitHub has no release that isn't one.
    const none = try fixture.found(false);
    try testing.expectEqual(null, none.release);
    try testing.expectEqual(null, none.failed);
}

test "an answer that can't be read is a failure, and the good one is kept" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    _ = try fixture.network.publish(.{ .version = "1.2.0" });
    _ = try fixture.found(false);
    try fixture.network.put("https://api.github.com/repos/stand-in/engine/releases/latest", .{ .bytes = "<html>" });
    const found = try fixture.found(false);
    try testing.expectEqual(error.BadAnswer, found.failed.?);
    try testing.expectFmt("1.2.0", "{f}", .{found.release.?.version});
}

test Offer {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const Case = struct { release: []const u8, archive: bool = true, checksums: bool = true, kind: engines.Kind = .managed, installed: []const u8, left: ?[]const u8 = null, expected: ?Offer.Kind };
    for ([_]Case{
        .{ .release = "1.2.0", .installed = "1.1.0", .expected = .update },
        .{ .release = "1.1.0", .installed = "1.1.0-rc.9", .expected = .update },
        .{ .release = "1.1.0", .installed = "1.1.0", .expected = null },
        // A build from the sources counts as the release it comes from.
        .{ .release = "1.1.0", .installed = "1.1.0+12.gabc1234", .kind = .external, .expected = null },
        .{ .release = "1.1.0", .installed = "1.2.0-rc.1", .expected = null },
        .{ .release = "1.2.0", .installed = "1.1.0", .kind = .external, .expected = .external },
        .{ .release = "1.2.0", .installed = "1.1.0", .left = "1.2.0", .expected = .left },
        .{ .release = "1.2.0", .installed = "1.1.0", .left = "1.3.0-rc.1", .expected = .left },
        .{ .release = "1.2.1", .installed = "1.1.0", .left = "1.2.0", .expected = .update },
        // Out before its files are.
        .{ .release = "1.2.0", .archive = false, .installed = "1.1.0", .expected = null },
        .{ .release = "1.2.0", .checksums = false, .installed = "1.1.0", .expected = null },
    }) |case| {
        const engine = &stand_in.engine;
        const version: Version = try .parse(case.release);
        const name: releases.Name = .{ .version = version, .target = .host };
        var files: std.ArrayList(Release.File) = .empty;
        for ([_]struct { bool, []const u8 }{
            .{ case.archive, try std.mem.concat(arena, u8, &.{ try name.write(arena, engine), releases.Target.host.extension() }) },
            .{ case.checksums, try std.fmt.allocPrint(arena, "engine-v{s}-sha256sums.txt", .{case.release}) },
        }) |file| if (file[0]) {
            const url = try std.fmt.allocPrint(arena, "https://github.com/stand-in/engine/releases/download/v{s}/{s}", .{ case.release, file[1] });
            try files.append(arena, .{ .name = file[1], .size = 1, .url = url });
        };
        var news: News = .init(testing.allocator);
        defer news.deinit();
        try news.take(engine, .{ .release = .{ .version = version, .prerelease = false, .page = "", .notes = "", .files = files.items } }, false);
        const installed: engines.Installed = .{ .id = "a", .engine = engine, .kind = case.kind, .program = "/engine", .version = try .parse(case.installed) };
        const offer = Offer.of(&news, installed, if (case.left) |left| try .parse(left) else null);
        try testing.expectEqual(case.expected, if (offer) |given| given.kind else null);
    }
}
