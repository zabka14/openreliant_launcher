//! Installing StarLancer with OpenReliant's own installer, `openreliant install`: what it is given, and
//! what its output means. It writes for a person at a terminal: a line for each file once the file is
//! whole, and its reasons on its standard error. How far a file is comes from the file itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const contract = @import("../core/game.zig");
const Request = contract.Request;
const disk = @import("../core/disk.zig");
const installs = @import("../core/install.zig");
const Failure = installs.Failure;
const Outcome = installs.Outcome;
const process = @import("../core/process.zig");
const stand_in = @import("../core/stand_in.zig");
const Disc = @import("disc.zig").Disc;
const readImage = @import("disc.zig").readImage;
const starlancer = @import("starlancer.zig");

/// The discs, by their places in the game's `media`.
const first_disc = 0;
const second_disc = 1;

/// What the installer does, in its order.
const Part = enum {
    unpack,
    first_archive,
    second_archive,

    fn step(part: Part) installs.Step {
        return .{ .label = switch (part) {
            .unpack => "Unpack the game",
            .first_archive => "Copy disc 1's archive",
            .second_archive => "Copy disc 2's archive",
        } };
    }

    /// The file the part makes in the game's folder, for the ones that make a single one.
    fn archive(part: Part) ?[]const u8 {
        return switch (part) {
            .unpack => null,
            .first_archive => "CD1.HOG",
            .second_archive => "CD2.HOG",
        };
    }

    fn medium(part: Part) usize {
        return if (part == .second_archive) second_disc else first_disc;
    }
};

const Parts = std.EnumSet(Part);

fn partsOf(request: Request) Parts {
    var parts: Parts = .empty;
    for (request.sources) |source| switch (source.medium) {
        first_disc => {
            parts.insert(.unpack);
            // Such a disc has its archives among the packed files.
            if (!request.release.one_medium) parts.insert(.first_archive);
        },
        second_disc => parts.insert(.second_archive),
        else => {},
    };
    if (request.asks) parts.insert(.second_archive);
    return parts;
}

/// About how much each part writes, in bytes, from the English discs: the game takes about 1.2 GB.
pub fn room(request: Request) u64 {
    const whole = 1_250_000_000;
    const first = 410_000_000;
    const second = 540_000_000;
    var bytes: u64 = 0;
    var parts = partsOf(request).iterator();
    while (parts.next()) |part| bytes += switch (part) {
        .unpack => if (request.release.one_medium) whole else whole - first - second,
        .first_archive => first,
        .second_archive => second,
    };
    return bytes;
}

pub fn install(run: *installs.Run, order: contract.Order) contract.InspectError!Outcome {
    const arena = run.job.arena();
    const io = run.job.io;
    var follower: Follower = .{ .run = run, .order = order, .sources = order.request.sources };
    var parts = partsOf(order.request).iterator();
    while (parts.next()) |part| try follower.parts.append(arena, .{ .part = part });
    const steps = try arena.alloc(installs.Step, follower.parts.items.len);
    for (steps, follower.parts.items) |*step, state| step.* = state.part.step();
    try run.steps(steps);
    try run.step(0);
    if (try follower.runInstaller()) |failure| return .{ .failed = failure };

    // The files of an install that stopped can look like the game, so the end above counts first.
    const found = try starlancer.game.inspect(arena, io, order.folder, null);
    if (found == .missing) return lacks(first_disc, found.missing);
    for (follower.parts.items) |state| if (follower.sourceOf(state.part) != null) if (state.part.archive()) |name| {
        if (try sizeIn(io, order.folder, name) == null) return lacks(state.part.medium(), name);
    };
    if (order.request.asks) if (try addSecond(&follower)) |failure| return .{ .failed = failure };
    if (order.request.release.one_medium and try sizeIn(io, order.folder, Part.first_archive.archive().?) == null) {
        return lacks(first_disc, Part.first_archive.archive().?);
    }
    if (!order.request.release.one_medium and try sizeIn(io, order.folder, Part.second_archive.archive().?) == null) {
        try run.warn(.{ .without_medium = second_disc });
    }
    return .done;
}

fn lacks(medium: usize, file: []const u8) Outcome {
    return .{ .failed = .{ .why = .{ .lacks = .{ .medium = medium, .file = file } } } };
}

/// Asks for disc 2, now that the installer has ended and holds disc 1 no more, and adds its archive to
/// the game with a second run. Returns why it couldn't.
fn addSecond(follower: *Follower) contract.InspectError!?Failure {
    const io = follower.run.job.io;
    const folder = follower.order.folder;
    const name = Part.second_archive.archive().?;
    const at = follower.parts.items.len - 1;
    try follower.reach(at);
    switch (try follower.run.medium(second_disc)) {
        .path => |path| {
            follower.sources = try follower.run.job.arena().dupe(Request.Source, &.{.{ .medium = second_disc, .path = path }});
            follower.last = null;
            follower.told = null;
            if (try follower.runInstaller()) |failure| return failure;
            if (try sizeIn(io, folder, name) == null) return lacks(second_disc, name).failed;
        },
        .without => {
            try follower.run.pass(at);
            // One cut short would pass for the whole one, and the game would read it.
            if (follower.order.unfinished) deleteIn(io, folder, name) catch |err| switch (err) {
                error.Canceled => |canceled| return canceled,
                else => |other| return .{ .why = .{ .unwritable = other } },
            };
        },
    }
    return null;
}

/// The size of the file `name` in the folder at `path`, whatever its case. Null when it isn't there, or
/// can't be read.
fn sizeIn(io: Io, path: []const u8, name: []const u8) Io.Cancelable!?u64 {
    var folder = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return if (err == error.Canceled) error.Canceled else null;
    defer folder.close(io);
    const disc: Disc = .{ .folder = folder };
    return disc.sizeOf(io, name) catch |err| if (err == error.Canceled) error.Canceled else null;
}

/// Deletes the file `name` in the folder at `path`, whatever its case.
fn deleteIn(io: Io, path: []const u8, name: []const u8) !void {
    var folder = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer folder.close(io);
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind == .file and std.ascii.eqlIgnoreCase(entry.name, name)) return folder.deleteFile(io, entry.name);
    }
}

/// The size of the archive that `part` copies, on its disc. Null when the disc doesn't tell: the install
/// says why, if it matters.
fn sizeOnDisc(arena: Allocator, io: Io, path: []const u8, engine: []const u8, part: Part) contract.InspectError!?u64 {
    const name = try std.fmt.allocPrint(arena, "GAME/{s}", .{part.archive().?});
    if (try sizeIn(io, path, name)) |size| return size;
    return switch (try readImage(arena, io, path, engine)) {
        .files => |files| (Disc{ .image = files }).sizeOf(io, name) catch null,
        .not => null,
    };
}

/// Follows the installer, for `process.follow`.
const Follower = struct {
    run: *installs.Run,
    order: contract.Order,
    /// The discs that this run of the installer is given.
    sources: []const Request.Source,
    parts: std.ArrayList(State) = .empty,
    /// The place in `parts` of the one that runs.
    at: usize = 0,
    /// The last file that is whole.
    last: ?[]const u8 = null,
    errors: std.ArrayList(u8) = .empty,
    told: ?u64 = null,

    const State = struct {
        part: Part,
        /// The size of its archive on the disc.
        total: ?u64 = null,
        /// The size of its archive in the game's folder before the install.
        before: ?u64 = null,
    };

    /// Runs the installer on `sources` to its end. Returns why it failed.
    fn runInstaller(follower: *Follower) contract.InspectError!?Failure {
        const arena = follower.run.job.arena();
        const io = follower.run.job.io;
        const order = follower.order;
        for (follower.parts.items) |*state| if (state.part.archive()) |name| {
            const path = follower.sourceOf(state.part) orelse continue;
            state.before = try sizeIn(io, order.folder, name);
            state.total = try sizeOnDisc(arena, io, path, order.engine, state.part);
        };
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ order.engine, "install" });
        for (follower.sources) |source| try argv.appendSlice(arena, &.{ "--from", source.path });
        try argv.append(arena, order.folder);
        const term = process.follow(follower.run.job.gpa, io, argv.items, follower) catch |err| switch (err) {
            error.Canceled, error.OutOfMemory => |other| return other,
            else => |other| return .{ .why = .{ .unstartable = other } },
        };
        return if (term.success()) null else try follower.failure();
    }

    /// The disc that `part` reads in this run. Null when the run doesn't have it.
    fn sourceOf(follower: *const Follower, part: Part) ?[]const u8 {
        for (follower.sources) |source| if (source.medium == part.medium()) return source.path;
        return null;
    }

    pub fn line(follower: *Follower, output: process.Output, text: []const u8) contract.InspectError!void {
        const arena = follower.run.job.arena();
        try follower.run.line(text);
        switch (output) {
            .stderr => try follower.errors.print(arena, "{s}\n", .{text}),
            .stdout => if (std.mem.startsWith(u8, text, "  ")) {
                const name = try arena.dupe(u8, text[2..]);
                follower.last = name;
                // The next archive's own first line comes only once it is copied.
                for (follower.parts.items, 0..) |state, index| {
                    const archive = state.part.archive() orelse continue;
                    if (std.ascii.eqlIgnoreCase(archive, name)) try follower.reach(index + 1);
                }
            },
        }
    }

    pub fn tick(follower: *Follower) Io.Cancelable!void {
        const io = follower.run.job.io;
        if (follower.parts.items[follower.at].part == .unpack and follower.at + 1 < follower.parts.items.len) {
            // Nothing says that the first archive is on its way but its file.
            const next = follower.parts.items[follower.at + 1];
            if (try sizeIn(io, follower.order.folder, next.part.archive().?) != next.before) try follower.reach(follower.at + 1);
        }
        const state = follower.parts.items[follower.at];
        const total = state.total orelse return;
        const size = try sizeIn(io, follower.order.folder, state.part.archive().?) orelse return;
        // The one of an install before, until the installer empties it.
        if (follower.told == null and size == state.before) return;
        if (size == follower.told) return;
        follower.told = size;
        try follower.run.progress(size, total);
    }

    /// Goes on to the part at `index`, unless it is there already or there is none.
    fn reach(follower: *Follower, index: usize) Io.Cancelable!void {
        if (index <= follower.at or index >= follower.parts.items.len) return;
        follower.at = index;
        follower.told = null;
        try follower.run.step(index);
    }

    /// Why the installer stopped, from what it wrote to its standard error.
    fn failure(follower: *const Follower) Allocator.Error!Failure {
        const label = "openreliant: ";
        const text = std.mem.trim(u8, follower.errors.items, " \n");
        const said = if (std.mem.startsWith(u8, text, label)) text[label.len..] else text;
        if (said.len == 0) return .{ .why = .other };
        return .{ .why = follower.explain(said), .said = said };
    }

    fn explain(follower: *const Follower, said: []const u8) Failure.Why {
        const Sign = enum { not_image, other_disc, twice_first, twice_second, unknown_release, needs_first, lacks_first, lacks_second, unpacked, failed_with, damaged };
        const signs = [_]struct { []const u8, Sign }{
            .{ " is neither a folder nor a disc image.", .not_image },
            .{ " only describes the disc.", .not_image },
            .{ " isn't a StarLancer disc:", .other_disc },
            .{ " are both StarLancer disc 1.", .twice_first },
            .{ " are both StarLancer disc 2.", .twice_second },
            .{ "not a release OpenReliant", .unknown_release },
            .{ " Installing needs disc 1.", .needs_first },
            .{ " has no GAME/CD1.HOG.", .lacks_first },
            .{ " has no GAME/CD2.HOG.", .lacks_second },
            .{ unpacked_lacks, .unpacked },
            .{ " can't be made: ", .failed_with },
            .{ "the install failed: ", .failed_with },
            .{ "the disc can't be read: ", .damaged },
            .{ "can't be unpacked", .damaged },
            .{ ", outside the install.", .damaged },
            .{ "isn't the installer it should be.", .damaged },
            .{ "the installer's list of files is damaged", .damaged },
            .{ " is damaged in the installer.", .damaged },
            .{ "isn't what the installer's list says it is.", .damaged },
        };
        if (std.mem.startsWith(u8, said, "there's no ")) return .{ .gone = follower.sourceIn(said) };
        const sign = for (signs) |sign| {
            if (std.mem.find(u8, said, sign[0]) != null) break sign[1];
        } else return .other;
        return switch (sign) {
            .not_image => .{ .not_image = follower.sourceIn(said) },
            .other_disc => .{ .other_disc = follower.sourceIn(said) },
            .twice_first => .{ .twice = first_disc },
            .twice_second => .{ .twice = second_disc },
            .unknown_release => .unknown_release,
            .needs_first => .{ .needs = first_disc },
            .lacks_first => .{ .lacks = .{ .medium = first_disc, .file = "GAME/CD1.HOG" } },
            .lacks_second => .{ .lacks = .{ .medium = second_disc, .file = "GAME/CD2.HOG" } },
            .unpacked => .{ .lacks = .{ .medium = first_disc, .file = std.mem.trimEnd(u8, afterLast(said, unpacked_lacks), ".") } },
            .failed_with => follower.explainError(afterLast(said, ": ")),
            .damaged => .{ .damaged = follower.damaged() },
        };
    }

    const unpacked_lacks = "the disc is unpacked, but it had no ";

    /// What Zig's error `name` means, as the installer passes it on.
    fn explainError(follower: *const Follower, name: []const u8) Failure.Why {
        const Known = enum { AccessDenied, PermissionDenied, ReadOnlyFileSystem, NotDir, FileBusy, NoSpaceLeft, DiskQuota, WriteFailed, EndOfImage, EndOfStream, BadSync, CorruptDirectory, NoLogicalBlock, InputOutput };
        return switch (std.meta.stringToEnum(Known, name) orelse return .other) {
            .AccessDenied => .{ .unwritable = error.AccessDenied },
            .PermissionDenied => .{ .unwritable = error.PermissionDenied },
            .ReadOnlyFileSystem => .{ .unwritable = error.ReadOnlyFileSystem },
            .NotDir => .{ .unwritable = error.NotDir },
            .FileBusy => .busy,
            .NoSpaceLeft, .DiskQuota => .full,
            // It hides why.
            .WriteFailed => if (follower.isFull()) .full else .other,
            .EndOfImage, .EndOfStream, .BadSync, .CorruptDirectory, .NoLogicalBlock, .InputOutput => .{ .damaged = follower.damaged() },
        };
    }

    fn isFull(follower: *const Follower) bool {
        const nothing = 16 * 1024 * 1024;
        const free = disk.free(follower.run.job.gpa, follower.order.folder) catch return false;
        return if (free) |bytes| bytes < nothing else false;
    }

    fn damaged(follower: *const Follower) Failure.Damaged {
        const sources = follower.sources;
        // Before its first file, the installer may be at either disc.
        const medium: ?usize = if (follower.last != null) follower.parts.items[follower.at].part.medium() else if (sources.len == 1) sources[0].medium else null;
        return .{ .medium = medium, .after = follower.last };
    }

    /// The source whose path is in `said`.
    fn sourceIn(follower: *const Follower, said: []const u8) []const u8 {
        const sources = follower.sources;
        for (sources) |source| if (std.mem.find(u8, said, source.path) != null) return source.path;
        return if (sources.len == 1) sources[0].path else said;
    }
};

fn afterLast(text: []const u8, sign: []const u8) []const u8 {
    const at = std.mem.findLast(u8, text, sign) orelse return text;
    return text[at + sign.len ..];
}

const Install = installs.Install;

/// A stand-in for OpenReliant, two folders that hold its discs' files, and a folder to install in. What
/// the stand-in writes was recorded from OpenReliant 1.1.0-rc.9, on discs made by hand.
const Fixture = struct {
    engine: stand_in.Program,
    folder: []const u8,
    sources: [2]Request.Source,
    release: contract.Release = .{ .name = "English release" },

    fn init() !Fixture {
        var engine: stand_in.Program = try .create("openreliant");
        errdefer engine.destroy();
        const arena = engine.arena();
        for ([_]struct { []const u8, []const u8 }{ .{ "one/GAME", "CD1.HOG" }, .{ "two/GAME", "CD2.HOG" } }) |disc| {
            try engine.tmp.dir.createDirPath(testing.io, disc[0]);
            try engine.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(arena, &disc), .data = "ten bytes!" });
        }
        try engine.tmp.dir.createDirPath(testing.io, "game");
        return .{
            .engine = engine,
            .folder = try std.fs.path.join(arena, &.{ engine.folder, "game" }),
            .sources = .{
                .{ .medium = 0, .path = try std.fs.path.join(arena, &.{ engine.folder, "one" }) },
                .{ .medium = 1, .path = try std.fs.path.join(arena, &.{ engine.folder, "two" }) },
            },
        };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.engine.destroy();
    }

    fn put(fixture: *Fixture, names: []const []const u8) !void {
        for (names) |name| try fixture.engine.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(fixture.engine.arena(), &.{ "game", name }), .data = "made" });
    }

    fn start(fixture: *Fixture, sources: []const Request.Source) !*Install {
        return fixture.startOrder(.{ .request = .{ .sources = sources, .release = &fixture.release }, .engine = fixture.engine.path, .folder = fixture.folder });
    }

    fn startOrder(fixture: *Fixture, order: contract.Order) !*Install {
        _ = fixture;
        const job: *Install = try .create(testing.allocator, testing.io, null);
        errdefer job.destroy();
        try job.start(installs.run, .{installs.Command{
            .game = &starlancer.game,
            .order = order,
            .engine = "OpenReliant 1.1.0-rc.9",
            .logs = null,
        }});
        return job;
    }

    /// Starts an install with disc 1 alone, which asks for the other, and waits until it does.
    fn startAsking(fixture: *Fixture, unfinished: bool) !*Install {
        try fixture.engine.reply("install", .{ .stdout = one_disc });
        const job = try fixture.startOrder(.{
            .request = .{ .sources = fixture.sources[0..1], .release = &fixture.release, .asks = true },
            .engine = fixture.engine.path,
            .folder = fixture.folder,
            .unfinished = unfinished,
        });
        errdefer job.destroy();
        while (true) switch (try waitNext(job)) {
            .medium => |medium| {
                try testing.expectEqual(1, medium);
                return job;
            },
            .ended => return error.TestExpectedQuestion,
            else => {},
        };
    }

    fn waitOutcome(job: *Install) !Outcome {
        while (true) switch (try waitNext(job)) {
            .ended => |outcome| return outcome,
            else => {},
        };
    }

    /// Runs an install to its end, and returns what it told, as text, and how it ended.
    fn play(fixture: *Fixture, sources: []const Request.Source) !struct { []const u8, Outcome } {
        const arena = fixture.engine.arena();
        const job = try fixture.start(sources);
        defer job.destroy();
        var text: std.ArrayList(u8) = .empty;
        while (true) switch (try waitNext(job)) {
            .steps => |steps| for (steps) |step| try text.print(arena, "[{s}] ", .{step.label}),
            .step => |index| try text.print(arena, "{d} ", .{index}),
            .warning => |warning| try text.print(arena, "without {d} ", .{warning.without_medium}),
            // Its strings are the job's.
            .ended => |outcome| return .{ text.items, switch (outcome) {
                .done => .done,
                .failed => |failure| .{ .failed = .{
                    .why = switch (failure.why) {
                        .gone => |path| .{ .gone = try arena.dupe(u8, path) },
                        .not_image => |path| .{ .not_image = try arena.dupe(u8, path) },
                        .other_disc => |path| .{ .other_disc = try arena.dupe(u8, path) },
                        .lacks => |what| .{ .lacks = .{ .medium = what.medium, .file = try arena.dupe(u8, what.file) } },
                        .damaged => |what| .{ .damaged = .{ .medium = what.medium, .after = if (what.after) |file| try arena.dupe(u8, file) else null } },
                        else => |why| why,
                    },
                    .said = if (failure.said) |said| try arena.dupe(u8, said) else null,
                } },
            } },
            .progress, .line, .medium, .log, .passed => {},
        };
    }

    fn waitNext(job: *Install) !installs.Event {
        for (0..2000) |_| {
            if (job.next()) |event| return event;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }
};

const unpacked =
    \\Installing StarLancer from one, disc 1 of the English release.
    \\  resource.hog
    \\  tcachehw.dat
    \\  shipstats.bin
    \\  gunstats.bin
    \\  missions/readme.txt
    \\  ITACLANG.DLL
    \\  LANCER.EXE
    \\  LANGUAGE.DLL
    \\
;
const both_discs = unpacked ++
    \\  CD1.HOG
    \\Copying disc 2's archive from two.
    \\  CD2.HOG
    \\StarLancer is installed in game. To play it: openreliant game
    \\
;
const one_disc = unpacked ++
    \\  CD1.HOG
    \\Disc 2's archive isn't installed. To add it, run openreliant install game again
    \\with disc 2 in a drive, or named with --from.
    \\StarLancer is installed in game. To play it: openreliant game
    \\
;
const second_alone =
    \\Adding disc 2's archive from two to the install in game.
    \\  CD2.HOG
    \\
;
const whole_game = [_][]const u8{ "resource.hog", "tcachehw.dat", "shipstats.bin", "LANGUAGE.DLL", "CD1.HOG" };

test "an install from both discs goes through its steps" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.put(&whole_game);
    try fixture.put(&.{"CD2.HOG"});
    try fixture.engine.reply("install", .{ .stdout = both_discs });
    const told, const outcome = try fixture.play(&fixture.sources);
    try testing.expect(outcome == .done);
    try testing.expectEqualStrings("[Unpack the game] [Copy disc 1's archive] [Copy disc 2's archive] 0 2 ", told);
    const given = try std.fmt.allocPrint(fixture.engine.arena(), "install\n--from\n{s}\n--from\n{s}\n{s}\n", .{ fixture.sources[0].path, fixture.sources[1].path, fixture.folder });
    try testing.expectEqualStrings(given, try fixture.engine.arguments());
}

test "without disc 2, the install tells what is missing" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.put(&whole_game);
    try fixture.engine.reply("install", .{ .stdout = one_disc });
    const told, const outcome = try fixture.play(fixture.sources[0..1]);
    try testing.expect(outcome == .done);
    try testing.expect(std.mem.endsWith(u8, told, "without 1 "));
    // With one that is there from before, it isn't.
    try fixture.put(&.{"CD2.HOG"});
    const again, _ = try fixture.play(fixture.sources[0..1]);
    try testing.expect(std.mem.find(u8, again, "without") == null);
}

test "disc 2 is asked for once the installer has let go of disc 1, then installed alone" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.engine.arena();
    try fixture.put(&whole_game);
    const job = try fixture.startAsking(false);
    defer job.destroy();
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "install\n--from\n{s}\n{s}\n", .{ fixture.sources[0].path, fixture.folder }), try fixture.engine.arguments());
    try fixture.engine.waitEnd();
    // Windows moves no folder that something is open in.
    try fixture.engine.tmp.dir.rename("one", fixture.engine.tmp.dir, "ejected", testing.io);

    try fixture.engine.tmp.dir.deleteFile(testing.io, "arguments.txt");
    try fixture.put(&.{"CD2.HOG"});
    try fixture.engine.reply("install", .{ .stdout = second_alone });
    job.answer(.{ .path = fixture.sources[1].path });
    try testing.expect(try Fixture.waitOutcome(job) == .done);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "install\n--from\n{s}\n{s}\n", .{ fixture.sources[1].path, fixture.folder }), try fixture.engine.arguments());
}

test "going on without disc 2 succeeds, and leaves no archive cut short by an install before" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const dir = fixture.engine.tmp.dir;
    try fixture.put(&whole_game);
    try fixture.put(&.{"CD2.HOG"});
    for ([_]bool{ false, true }) |unfinished| {
        const job = try fixture.startAsking(unfinished);
        defer job.destroy();
        job.answer(.without);
        try testing.expectEqual(2, (try Fixture.waitNext(job)).passed);
        const next = try Fixture.waitNext(job);
        if (!unfinished) {
            // The player put it there.
            try testing.expect(next.ended == .done);
            try dir.access(testing.io, "game/CD2.HOG", .{});
        } else {
            try testing.expectEqual(1, next.warning.without_medium);
            try testing.expect(try Fixture.waitOutcome(job) == .done);
            try testing.expectError(error.FileNotFound, dir.access(testing.io, "game/CD2.HOG", .{}));
        }
    }
}

test "a disc 2 that fails is the one that is blamed" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.put(&whole_game);
    for ([_]struct { []const u8, Failure.Why }{
        .{ "openreliant: the install failed: EndOfImage\n", .{ .damaged = .{ .medium = 1, .after = null } } },
        // It succeeds, and leaves nothing.
        .{ "", .{ .lacks = .{ .medium = 1, .file = "CD2.HOG" } } },
    }) |case| {
        const job = try fixture.startAsking(false);
        defer job.destroy();
        try fixture.engine.reply("install", .{ .stderr = case[0], .exit = @intFromBool(case[0].len > 0) });
        job.answer(.{ .path = fixture.sources[1].path });
        try testing.expectEqualDeep(case[1], (try Fixture.waitOutcome(job)).failed.why);
    }
}

test "the size of an archive tells how far it is" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    // Left by an install before.
    try fixture.put(&.{"CD1.HOG"});
    try fixture.engine.reply("install", .{ .stdout = unpacked });
    try fixture.engine.hold();
    const job = try fixture.start(&fixture.sources);
    defer job.destroy();
    _ = try fixture.engine.arguments();
    try testing.io.sleep(.fromMilliseconds(300), .awake);
    while (job.next()) |event| {
        try testing.expect(event != .progress);
        if (event == .step) try testing.expectEqual(0, event.step);
    }
    const file = try fixture.engine.tmp.dir.createFile(testing.io, "game/CD1.HOG", .{});
    defer file.close(testing.io);
    try file.writeStreamingAll(testing.io, "seven b");
    try testing.expectEqual(1, (try Fixture.waitNext(job)).step);
    while (true) {
        const progress = (try Fixture.waitNext(job)).progress;
        try testing.expectEqual(10, progress.total);
        if (progress.done == 7) break;
    }
}

test "an installer that ends well isn't enough" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.engine.reply("install", .{ .stdout = both_discs });
    try testing.expectEqualStrings("resource.hog", (try fixture.play(&fixture.sources))[1].failed.why.lacks.file);
    try fixture.put(whole_game[0..4]);
    try testing.expectEqualStrings("CD1.HOG", (try fixture.play(&fixture.sources))[1].failed.why.lacks.file);
    try fixture.put(&whole_game);
    const lacking = (try fixture.play(&fixture.sources))[1].failed.why.lacks;
    try testing.expectEqualStrings("CD2.HOG", lacking.file);
    try testing.expectEqual(1, lacking.medium.?);
    // And a folder that holds the game isn't, when the installer failed.
    try fixture.put(&.{"CD2.HOG"});
    try fixture.engine.reply("install", .{ .stdout = both_discs, .exit = 1 });
    const failure = (try fixture.play(&fixture.sources))[1].failed;
    try testing.expect(failure.why == .other and failure.said == null);
}

test "what the installer reports is understood" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.engine.arena();
    const one = fixture.sources[0].path;
    const two = fixture.sources[1].path;
    const Case = struct { errors: []const u8, why: Failure.Why, stdout: []const u8 = "" };
    const say = struct {
        fn say(memory: Allocator, comptime format: []const u8, path: []const u8) ![]const u8 {
            return std.fmt.allocPrint(memory, "openreliant: " ++ format ++ "\n", .{path});
        }
    }.say;
    for ([_]Case{
        .{ .errors = try say(arena, "there's no {s}.", two), .why = .{ .gone = two } },
        .{ .errors = try say(arena, "{s} is neither a folder nor a disc image.", two), .why = .{ .not_image = two } },
        .{ .errors = try say(arena, "{s} only describes the disc. Name its .bin instead.", one), .why = .{ .not_image = one } },
        .{ .errors = try say(arena, "{s} isn't a StarLancer disc: it has neither LANCER.CAB nor GAME/CD2.HOG.", one), .why = .{ .other_disc = one } },
        .{ .errors = "openreliant: disc2.iso and disc2.bin are both StarLancer disc 2.\n", .why = .{ .twice = 1 } },
        .{ .errors = "openreliant: disc1.iso has StarLancer's installer, but it's not a release OpenReliant\nknows: its LANCER.CAB is 295 bytes.\n", .why = .unknown_release },
        .{ .errors = "openreliant: disc2.iso is StarLancer disc 2. Installing needs disc 1.\n", .why = .{ .needs = 0 } },
        .{ .errors = "openreliant: disc2.iso has no GAME/CD2.HOG.\n", .why = .{ .lacks = .{ .medium = 1, .file = "GAME/CD2.HOG" } }, .stdout = unpacked ++ "  CD1.HOG\n" },
        .{ .errors = "openreliant: the disc is unpacked, but it had no LANGUAGE.DLL.\n", .why = .{ .lacks = .{ .medium = 0, .file = "LANGUAGE.DLL" } } },
        .{ .errors = "openreliant: the disc can't be read: BadSync\n", .why = .{ .damaged = .{ .medium = null, .after = null } } },
        .{ .errors = "openreliant: the install failed: EndOfImage\n", .why = .{ .damaged = .{ .medium = 0, .after = "LANGUAGE.DLL" } }, .stdout = unpacked },
        .{ .errors = "openreliant: the install failed: EndOfImage\n", .why = .{ .damaged = .{ .medium = 1, .after = "CD1.HOG" } }, .stdout = unpacked ++ "  CD1.HOG\n" },
        .{ .errors = "openreliant: the cabinet has a file named ../evil.txt, outside the install.\n", .why = .{ .damaged = .{ .medium = null, .after = null } } },
        .{ .errors = "openreliant: resource.hog can't be unpacked from the cabinet: Truncated CAB header\n", .why = .{ .damaged = .{ .medium = null, .after = null } } },
        .{ .errors = "openreliant: setup.EXE isn't the installer it should be.\n", .why = .{ .damaged = .{ .medium = null, .after = null } } },
        .{ .errors = "openreliant: C:\\Games: here can't be made: NotDir\n", .why = .{ .unwritable = error.NotDir } },
        .{ .errors = "openreliant: the install failed: AccessDenied\n", .why = .{ .unwritable = error.AccessDenied } },
        .{ .errors = "openreliant: the install failed: FileBusy\n", .why = .busy },
        .{ .errors = "openreliant: the install failed: NoSpaceLeft\n", .why = .full },
        .{ .errors = "openreliant: something new.\n", .why = .other },
        .{ .errors = "", .why = .other },
    }) |case| {
        try fixture.engine.reply("install", .{ .stdout = case.stdout, .stderr = case.errors, .exit = 1 });
        const failure = (try fixture.play(&fixture.sources))[1].failed;
        try testing.expectEqualDeep(case.why, failure.why);
        const said = std.mem.trim(u8, case.errors["openreliant: ".len * @intFromBool(case.errors.len > 0) ..], "\n");
        try testing.expectEqualStrings(said, failure.said orelse "");
    }
}

test "a cancelled install stops the installer" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.engine.reply("install", .{ .stdout = unpacked });
    try fixture.engine.hold();
    const job = try fixture.start(&fixture.sources);
    _ = try fixture.engine.arguments();
    job.destroy();
    try fixture.engine.release();
    try testing.io.sleep(.fromMilliseconds(200), .awake);
    try testing.expectError(error.FileNotFound, fixture.engine.tmp.dir.access(testing.io, "ended.txt", .{}));
}

test room {
    const small: contract.Release = .{ .name = "One disc", .one_medium = true };
    const large: contract.Release = .{ .name = "Two discs" };
    const sources = [_]Request.Source{ .{ .medium = 0, .path = "" }, .{ .medium = 1, .path = "" } };
    // About 1.2 GB either way.
    try testing.expectEqual(room(.{ .sources = &sources, .release = &large }), room(.{ .sources = sources[0..1], .release = &small }));
    // A disc that is asked for later needs its room too.
    try testing.expectEqual(room(.{ .sources = &sources, .release = &large }), room(.{ .sources = sources[0..1], .release = &large, .asks = true }));
    try testing.expect(room(.{ .sources = sources[1..], .release = &large }) > 535_385_670);
}
