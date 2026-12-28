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
const Stage = @import("../core/stage.zig").Stage;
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
    translation,
    /// Of a completion alone.
    place,

    fn step(part: Part) installs.Step {
        return .{ .label = switch (part) {
            .unpack => "Unpack the game",
            .first_archive => "Copy disc 1's archive",
            .second_archive => "Copy disc 2's archive",
            .translation => "Add the translation",
            .place => "Put the files in the game's folder",
        } };
    }

    /// The file the part makes in the game's folder, for the ones that make a single one.
    fn archive(part: Part) ?[]const u8 {
        return switch (part) {
            .unpack, .translation, .place => null,
            .first_archive => "CD1.HOG",
            .second_archive => "CD2.HOG",
        };
    }

    /// The disc it reads, for the ones that read one.
    fn medium(part: Part) ?usize {
        return switch (part) {
            .unpack, .first_archive => first_disc,
            .second_archive => second_disc,
            .translation, .place => null,
        };
    }
};

const Parts = std.EnumSet(Part);

fn partsOf(request: Request) Parts {
    var parts: Parts = .empty;
    for (request.sources) |source| switch (source.medium) {
        first_disc => {
            parts.insert(.unpack);
            // Such a disc has its archives among the packed files.
            if (!request.isOneMedium()) parts.insert(.first_archive);
        },
        second_disc => parts.insert(.second_archive),
        else => {},
    };
    if (request.asks) parts.insert(.second_archive);
    if (request.translation != null) parts.insert(.translation);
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
        .unpack => if (request.isOneMedium()) whole else whole - first - second,
        .first_archive => first,
        .second_archive => second,
        // Over the files that are there.
        .translation => 1_000_000,
        // On the same disk.
        .place => 0,
    };
    return bytes;
}

/// The files a translation replaces. One in a folder is made of them.
const translated = [_][]const u8{ "LANGUAGE.DLL", "ITACLANG.DLL" };

/// Why the translation at `path` can't be installed, as far as its folder tells. The installer comes to
/// it last, after all it has to copy. A program is left to OpenReliant, which reads it and never runs it.
fn translationLacks(io: Io, path: []const u8) Io.Cancelable!?Failure.Why {
    var folder = Io.Dir.cwd().openDir(io, path, .{}) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        error.FileNotFound => .{ .gone = path },
        error.NotDir => null,
        else => .{ .translation_unreadable = .{ .path = path, .err = err } },
    };
    folder.close(io);
    for (translated) |file| {
        if (try sizeIn(io, path, file) == null) return .{ .translation_lacks = .{ .path = path, .file = file } };
    }
    return null;
}

pub fn install(run: *installs.Run, given: contract.Order) contract.InspectError!Outcome {
    const arena = run.job.arena();
    const io = run.job.io;
    var order = given;
    if (try firstIsWhole(arena, io, given)) {
        // The installer adds disc 2 alone to a game that is there.
        order.request.sources = for (given.request.sources) |*source| {
            if (source.medium == second_disc) break source[0..1];
        } else &.{};
        try run.whole(first_disc);
    } else if (given.request.copied.isSet(first_disc)) return .{ .failed = .{ .why = .{ .needs = first_disc } } };
    var follower: Follower = .{ .run = run, .order = order, .sources = order.request.sources };
    var parts = partsOf(order.request).iterator();
    while (parts.next()) |part| try follower.parts.append(run.job.arena(), .{ .part = part });
    try follower.tellSteps();
    if (order.request.translation) |path| if (try translationLacks(io, path)) |why| return .{ .failed = .{ .why = why } };
    try run.step(0);
    const from_first = follower.sourceOf(.unpack) != null;
    const from_second = follower.sourceOf(.second_archive) != null;
    if (follower.sources.len > 0) if (try follower.runInstaller()) |failure| return .{ .failed = failure };

    // The files of an install that stopped can look like the game, so the end above counts first.
    const found = try starlancer.game.inspect(run.job.arena(), io, order.folder, null);
    switch (found) {
        // OpenReliant looks for the game in the folder it is given, and not further down.
        .installed => |folder| if (!std.mem.eql(u8, folder, order.folder)) return lacks(first_disc, starlancer.needed[0][0]),
        .missing => |file| return lacks(first_disc, file),
        // What it holds is told by the archives below, or by the launcher's own look.
        .medium, .no_folder, .unreadable, .nothing => {},
    }
    for (follower.parts.items) |state| if (follower.sourceOf(state.part) != null) if (state.part.archive()) |name| {
        if (try sizeIn(io, order.folder, name) == null) return lacks(state.part.medium(), name);
    };
    if (order.request.asks) {
        if (try addSecond(&follower)) |failure| return .{ .failed = failure };
    } else if (from_first and !from_second and !order.request.isOneMedium()) {
        if (try dropUnfinished(order, io)) |failure| return .{ .failed = failure };
    }
    if (order.request.isOneMedium() and try sizeIn(io, order.folder, Part.first_archive.archive().?) == null) {
        return lacks(first_disc, Part.first_archive.archive().?);
    }
    if (!order.request.isOneMedium() and try sizeIn(io, order.folder, Part.second_archive.archive().?) == null) {
        try run.warn(.{ .without_medium = second_disc });
    }
    // In a run of its own: OpenReliant leaves a translation out, without a word, along with disc 2 alone.
    if (order.request.translation) |path| return addTranslation(&follower, path, from_first);
    return .done;
}

/// The folder in the game's folder that holds a copy of the game's text while a translation replaces it.
const aside = "launcher.text";

/// Adds the translation at `path` to the game in the order's folder, in a run of the installer of its
/// own. The game's text is set aside first, so that the game stays whole whatever stops the translation:
/// one that is wrong, a full disk, or a reason the installer doesn't give. The install is then done
/// without the translation, and fails only when the text can't be put back. `fresh` says whether this
/// install wrote the game's text: where it didn't, a copy that an install before left holds it.
fn addTranslation(follower: *Follower, path: []const u8, fresh: bool) contract.InspectError!Outcome {
    const run = follower.run;
    const arena = run.job.arena();
    const io = run.job.io;
    const folder = follower.order.folder;
    setAside(arena, io, folder, fresh) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |other| return other,
        // Nothing was written to the game's text.
        else => |other| {
            try run.warn(.{ .without_translation = .{ .why = whyNotWritten(other) } });
            return .done;
        },
    };
    const failure = try follower.translate(path) orelse {
        dropAside(io, folder);
        return .done;
    };
    // The installer reads the whole translation before it writes, so the game keeps its own text when the
    // translation is what is wrong. The other reasons may come once the text is half written.
    if (!isOfTranslation(failure.why)) putBack(arena, io, folder) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |other| return other,
        else => return .{ .failed = failure },
    };
    dropAside(io, folder);
    try run.warn(.{ .without_translation = failure });
    return .done;
}

/// Copies the files of the game's text in `folder` to its folder `aside`. A copy that is there is kept
/// unless `fresh`: an install before left it, and the text in the game's folder may be half translated.
fn setAside(arena: Allocator, io: Io, folder: []const u8, fresh: bool) !void {
    var game = try Io.Dir.cwd().openDir(io, folder, .{ .iterate = true });
    defer game.close(io);
    for (translated) |name| {
        const copy = try std.fmt.allocPrint(arena, "{s}/{s}", .{ aside, name });
        if (!fresh) if (game.access(io, copy, .{})) continue else |err| if (err != error.FileNotFound) return err;
        // One that isn't there has nothing to keep.
        const original = try nameIn(arena, io, game, name) orelse continue;
        try game.copyFile(original, game, copy, io, .{ .make_path = true, .replace = true });
    }
}

/// Puts the copies in the folder `aside` back in the game's folder, in place of the files of the same name
/// in any case.
fn putBack(arena: Allocator, io: Io, folder: []const u8) !void {
    var game = try Io.Dir.cwd().openDir(io, folder, .{ .iterate = true });
    defer game.close(io);
    for (translated) |name| {
        const copy = try std.fmt.allocPrint(arena, "{s}/{s}", .{ aside, name });
        game.access(io, copy, .{}) catch |err| if (err == error.FileNotFound) continue else return err;
        var others: std.ArrayList([]const u8) = .empty;
        var entries = game.iterate();
        while (try entries.next(io)) |entry| {
            if (entry.kind == .file and std.ascii.eqlIgnoreCase(entry.name, name)) try others.append(arena, try arena.dupe(u8, entry.name));
        }
        const target = if (others.items.len > 0) others.items[0] else name;
        try game.rename(copy, game, target, io);
        // Where names have a case, the translation may have written one of its own beside the game's.
        for (others.items[@min(1, others.items.len)..]) |other| try game.deleteFile(io, other);
    }
}

/// Deletes the folder `aside` and the copies in it. One that stays is told nothing of, and harms nothing.
fn dropAside(io: Io, folder: []const u8) void {
    var game = Io.Dir.cwd().openDir(io, folder, .{}) catch return;
    defer game.close(io);
    for (translated) |name| {
        var buffer: [std.fs.max_path_bytes]u8 = undefined;
        const copy = std.fmt.bufPrint(&buffer, "{s}/{s}", .{ aside, name }) catch continue;
        game.deleteFile(io, copy) catch {};
    }
    game.deleteDir(io, aside) catch {};
}

/// The name in `folder` of the file `name`, whatever its case. Null when it isn't there.
fn nameIn(arena: Allocator, io: Io, folder: Io.Dir, name: []const u8) !?[]const u8 {
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind == .file and std.ascii.eqlIgnoreCase(entry.name, name)) return try arena.dupe(u8, entry.name);
    }
    return null;
}

/// Why a file couldn't be written, from Zig's error.
fn whyNotWritten(err: anyerror) Failure.Why {
    return switch (err) {
        error.FileBusy => .busy,
        error.NoSpaceLeft, error.DiskQuota => .full,
        else => .{ .unwritable = err },
    };
}

fn isOfTranslation(why: Failure.Why) bool {
    return switch (why) {
        .gone, .not_translation, .translation_damaged, .translation_lacks, .translation_unreadable => true,
        else => false,
    };
}

/// The modules that hold the game's text, under the names the game reads: the Russian release adds its
/// own, which start with an R, to the others.
const texts = translated ++ [_][]const u8{ "RANGUAGE.DLL", "RTACLANG.DLL" };

/// Adds to the game in the order's folder what the request asks for: the discs' archives, and a
/// translation or the text of disc 1. The installer writes on a stage, and its files go in the game's
/// folder only once they are all whole.
pub fn complete(run: *installs.Run, order: contract.Order) contract.InspectError!Outcome {
    return addTo(run, order) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |other| other,
        else => |other| .{ .failed = .{ .why = whyNotWritten(other) } },
    };
}

fn addTo(run: *installs.Run, order: contract.Order) !Outcome {
    const arena = run.job.arena();
    const io = run.job.io;
    const request = order.request;
    var follower: Follower = .{ .run = run, .order = order, .sources = &.{} };
    // A translation costs little to try, so one that is wrong stops it before the discs are read.
    if (request.translation != null) try follower.parts.append(arena, .{ .part = .translation });
    var parts = partsOf(request).iterator();
    while (parts.next()) |part| if (part != .translation) try follower.parts.append(arena, .{ .part = part });
    try follower.parts.append(arena, .{ .part = .place });
    try follower.tellSteps();
    if (request.translation) |path| if (try translationLacks(io, path)) |why| return .{ .failed = .{ .why = why } };
    try run.step(0);

    const stage: Stage = try .open(run, order.folder);
    defer stage.close();
    var moves: std.ArrayList(Stage.Move) = .empty;
    if (request.translation) |path| {
        const folder = try stage.folder("text");
        try pretendGame(io, folder);
        follower.order.folder = folder;
        if (try follower.translate(path)) |failure| return .{ .failed = failure };
        for (translated) |name| {
            // The one that `pretendGame` made is empty.
            if (try sizeIn(io, folder, name) orelse 0 == 0) return .{ .failed = .{ .why = .{ .translation_lacks = .{ .path = path, .file = name } } } };
            try moves.append(arena, .{ .from = try std.fs.path.join(arena, &.{ folder, name }), .name = name });
        }
    }
    if (request.sources.len > 0) {
        const folder = try stage.folder("discs");
        follower.order.folder = folder;
        follower.sources = request.sources;
        if (follower.sourceOf(.unpack) == null) try pretendGame(io, folder);
        try follower.reach(@intFromBool(request.translation != null));
        if (try follower.runInstaller()) |failure| return .{ .failed = failure };
        if (request.original_text) for (texts, 0..) |name, index| {
            if (try sizeIn(io, folder, name) == null) {
                if (index < translated.len) return lacks(first_disc, name);
                continue;
            }
            try moves.append(arena, .{ .from = try std.fs.path.join(arena, &.{ folder, name }), .name = name });
        };
        // The large ones go last (`Stage.place`).
        for ([_]Part{ .first_archive, .second_archive }) |part| {
            const name = part.archive().?;
            if (try sizeIn(io, folder, name) == null) {
                if (follower.sourceOf(part) != null and !request.isOneMedium()) return lacks(part.medium(), name);
                continue;
            }
            // What comes with the text, or on the one disc, is for a game that lacks it.
            const asked = follower.sourceOf(part) != null and !(part == .first_archive and request.original_text);
            if (!asked and try isWhole(io, order.folder, name)) continue;
            try moves.append(arena, .{ .from = try std.fs.path.join(arena, &.{ folder, name }), .name = name });
        }
    }
    try follower.reach(follower.parts.items.len - 1);
    try run.job.check();
    try stage.place(moves.items);
    return .done;
}

/// Makes `folder` one that the installer adds to: it does for any that has the game's files, whatever
/// they hold.
fn pretendGame(io: Io, folder: []const u8) !void {
    var made = try Io.Dir.cwd().openDir(io, folder, .{});
    defer made.close(io);
    for (starlancer.needed) |names| try made.writeFile(io, .{ .sub_path = names[0], .data = "" });
}

/// The discs whose archives aren't in the game's folder, or are cut short.
pub fn missing(io: Io, folder: []const u8) Io.Cancelable!contract.MediaSet {
    var discs: contract.MediaSet = .empty;
    for ([_]Part{ .first_archive, .second_archive }) |part| {
        if (!try isWhole(io, folder, part.archive().?)) discs.set(part.medium().?);
    }
    return discs;
}

/// Whether the folder at `path` has the archive `name`, of the size that its header gives
/// (`docs/formats/hog.md` in OpenReliant). One that can't be read is there, for all the launcher knows.
fn isWhole(io: Io, path: []const u8, name: []const u8) Io.Cancelable!bool {
    const size = try sizeIn(io, path, name) orelse return false;
    var folder = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return if (err == error.Canceled) error.Canceled else true;
    defer folder.close(io);
    var entries = folder.iterate();
    while (entries.next(io) catch |err| return if (err == error.Canceled) error.Canceled else true) |entry| {
        if (!std.ascii.eqlIgnoreCase(entry.name, name)) continue;
        const file = folder.openFile(io, entry.name, .{}) catch |err| return if (err == error.Canceled) error.Canceled else true;
        defer file.close(io);
        var header: [8]u8 = undefined;
        const read = file.readPositionalAll(io, &header, 0) catch |err| return if (err == error.Canceled) error.Canceled else true;
        return read == header.len and std.mem.eql(u8, header[0..4], "BIGF") and std.mem.readInt(u32, header[4..8], .big) == size;
    }
    return false;
}

/// Whether an install that stopped left all of disc 1 in the folder, so that only disc 2 is to be copied,
/// whether it is given or asked for. The launcher keeps that disc 1's archive, its last file, was whole. The folder may have changed since.
fn firstIsWhole(arena: Allocator, io: Io, order: contract.Order) contract.InspectError!bool {
    if (std.mem.findScalar(usize, order.whole, first_disc) == null or order.request.isOneMedium()) return false;
    var first: ?[]const u8 = null;
    var goes_on = order.request.asks;
    for (order.request.sources) |source| switch (source.medium) {
        first_disc => first = source.path,
        second_disc => goes_on = true,
        else => {},
    };
    if (!goes_on) return false;
    if (try starlancer.game.inspect(arena, io, order.folder, null) != .installed) return false;
    const there = try sizeIn(io, order.folder, Part.first_archive.archive().?) orelse return false;
    // Without the disc, its header tells its size.
    const path = first orelse return order.request.copied.isSet(first_disc) and try isWhole(io, order.folder, Part.first_archive.archive().?);
    return there == try sizeOnDisc(arena, io, path, order.engine, .first_archive);
}

fn lacks(medium: ?usize, file: []const u8) Outcome {
    return .{ .failed = .{ .why = .{ .lacks = .{ .medium = medium, .file = file } } } };
}

/// Asks for disc 2, now that the installer has ended and holds disc 1 no more, and adds its archive to
/// the game with a second run. Returns why it couldn't.
fn addSecond(follower: *Follower) contract.InspectError!?Failure {
    const io = follower.run.job.io;
    const folder = follower.order.folder;
    const name = Part.second_archive.archive().?;
    const at = follower.placeOf(.second_archive).?;
    try follower.reach(at);
    switch (try follower.run.medium(second_disc)) {
        .path => |path| {
            follower.sources = try follower.run.job.arena().dupe(Request.Source, &.{.{ .medium = second_disc, .path = path }});
            if (try follower.runInstaller()) |failure| return failure;
            if (try sizeIn(io, folder, name) == null) return lacks(second_disc, name).failed;
        },
        // It answers another question.
        .noted => unreachable,
        .without => {
            try follower.run.pass(at);
            return dropUnfinished(follower.order, io);
        },
    }
    return null;
}

/// Deletes disc 2's archive where an install that stopped may have left it, since the player installs
/// without that disc: one cut short would pass for the whole one, and the game would read it. Returns why
/// it couldn't.
fn dropUnfinished(order: contract.Order, io: Io) Io.Cancelable!?Failure {
    if (!order.unfinished) return null;
    deleteIn(io, order.folder, Part.second_archive.archive().?) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => |other| .{ .why = .{ .unwritable = other } },
    };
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

/// Follows the installer, for `process.followHolding`.
const Follower = struct {
    run: *installs.Run,
    order: contract.Order,
    /// The discs that this run of the installer is given.
    sources: []const Request.Source,
    /// The translation that this run is given.
    translation: ?[]const u8 = null,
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

    fn tellSteps(follower: *const Follower) contract.InspectError!void {
        const steps = try follower.run.job.arena().alloc(installs.Step, follower.parts.items.len);
        for (steps, follower.parts.items) |*step, state| step.* = state.part.step();
        try follower.run.steps(steps);
    }

    /// Adds the translation at `path` to the game in the folder, with a run of the installer of its own.
    fn translate(follower: *Follower, path: []const u8) contract.InspectError!?Failure {
        if (follower.placeOf(.translation)) |index| try follower.reach(index);
        follower.sources = &.{};
        follower.translation = path;
        defer follower.translation = null;
        return follower.runInstaller();
    }

    /// Runs the installer on `sources` and `translation` to its end. Returns why it failed.
    fn runInstaller(follower: *Follower) contract.InspectError!?Failure {
        const arena = follower.run.job.arena();
        const io = follower.run.job.io;
        const order = follower.order;
        follower.last = null;
        follower.told = null;
        follower.errors = .empty;
        for (follower.parts.items) |*state| if (state.part.archive()) |name| {
            const path = follower.sourceOf(state.part) orelse continue;
            state.before = try sizeIn(io, order.folder, name);
            state.total = try sizeOnDisc(arena, io, path, order.engine, state.part);
        };
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ order.engine, "install" });
        if (order.request.release == null and follower.sourceOf(.unpack) != null) try argv.append(arena, "--force");
        if (follower.translation) |path| try argv.appendSlice(arena, &.{ "--translation", path });
        for (follower.sources) |source| try argv.appendSlice(arena, &.{ "--from", source.path });
        try argv.append(arena, order.folder);
        const term = process.followHolding(follower.run.job.gpa, io, argv.items, follower.run.held, follower) catch |err| switch (err) {
            error.Canceled, error.OutOfMemory => |other| return other,
            else => |other| return .{ .why = .{ .unstartable = other } },
        };
        return if (term.success()) null else try follower.failure();
    }

    /// The place of `part` in `parts`. Null when the install doesn't have it.
    fn placeOf(follower: *const Follower, part: Part) ?usize {
        for (follower.parts.items, 0..) |state, index| if (state.part == part) return index;
        return null;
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
                    if (!std.ascii.eqlIgnoreCase(archive, name)) continue;
                    try follower.run.whole(state.part.medium().?);
                    try follower.reach(index + 1);
                }
            },
        }
    }

    pub fn tick(follower: *Follower) Io.Cancelable!void {
        const io = follower.run.job.io;
        if (follower.parts.items[follower.at].part == .unpack and follower.at + 1 < follower.parts.items.len) {
            // Nothing says that the first archive is on its way but its file.
            const next = follower.parts.items[follower.at + 1];
            if (next.part.archive()) |name| if (try sizeIn(io, follower.order.folder, name) != next.before) try follower.reach(follower.at + 1);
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
        const Sign = enum { not_image, other_disc, twice_first, twice_second, unknown_release, needs_first, lacks_first, lacks_second, unpacked, failed_with, damaged, translation_lacks, not_translation, translation_damaged, unreadable };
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
            .{ " is no translation: it ", .translation_lacks },
            .{ " is no translation OpenReliant can read.", .not_translation },
            .{ " is damaged: its ", .translation_damaged },
            .{ " can't be read: ", .unreadable },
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
            .translation_lacks => .{ .translation_lacks = .{
                .path = follower.sourceIn(said),
                .file = std.mem.trimEnd(u8, afterLast(said, " no "), "."),
            } },
            .not_translation => .{ .not_translation = follower.sourceIn(said) },
            .translation_damaged => .{ .translation_damaged = follower.sourceIn(said) },
            .unreadable => follower.explainUnread(follower.sourceIn(said), afterLast(said, ": ")),
        };
    }

    /// What Zig's error `name` means for the translation at `path`, the one thing the installer names
    /// when it can't read it.
    fn explainUnread(_: *const Follower, path: []const u8, name: []const u8) Failure.Why {
        const Known = enum { StreamTooLong, AccessDenied, PermissionDenied, FileBusy, InputOutput };
        return switch (std.meta.stringToEnum(Known, name) orelse return .other) {
            // No translation is that large.
            .StreamTooLong => .{ .not_translation = path },
            inline else => |known| .{ .translation_unreadable = .{ .path = path, .err = @field(anyerror, @tagName(known)) } },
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

    /// The path in `said`, of those the installer was given: the longest, since one may be inside
    /// another.
    fn sourceIn(follower: *const Follower, said: []const u8) []const u8 {
        var found: ?[]const u8 = null;
        if (follower.translation) |path| if (std.mem.find(u8, said, path) != null) {
            found = path;
        };
        for (follower.sources) |source| {
            if (found) |path| if (path.len >= source.path.len) continue;
            if (std.mem.find(u8, said, source.path) != null) found = source.path;
        }
        return found orelse if (follower.sources.len == 1 and follower.translation == null) follower.sources[0].path else said;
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
    /// Whether the launcher knows the release.
    known: bool = true,
    translation: ?[]const u8 = null,
    original_text: bool = false,
    /// Whether what is started adds to the game in the folder.
    completes: bool = false,
    /// Why the last one was done without its translation.
    refused: ?Failure = null,

    fn init() !Fixture {
        var engine: stand_in.Program = try .create("openreliant");
        errdefer engine.destroy();
        const arena = engine.arena();
        for ([_]struct { []const u8, []const u8 }{ .{ "one/GAME", "CD1.HOG" }, .{ "two/GAME", "CD2.HOG" } }) |disc| {
            try engine.tmp.dir.createDirPath(testing.io, disc[0]);
            try engine.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(arena, &disc), .data = "ten bytes!" });
        }
        try engine.tmp.dir.createDirPath(testing.io, "game");
        const folder = try std.fs.path.join(arena, &.{ engine.folder, "game" });
        const sources: [2]Request.Source = .{
            .{ .medium = 0, .path = try std.fs.path.join(arena, &.{ engine.folder, "one" }) },
            .{ .medium = 1, .path = try std.fs.path.join(arena, &.{ engine.folder, "two" }) },
        };
        // The engine's memory is copied here: what is made in it after that would be lost.
        return .{ .engine = engine, .folder = folder, .sources = sources };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.engine.destroy();
    }

    fn put(fixture: *Fixture, names: []const []const u8) !void {
        for (names) |name| try fixture.engine.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(fixture.engine.arena(), &.{ "game", name }), .data = "made" });
    }

    fn start(fixture: *Fixture, sources: []const Request.Source) !*Install {
        return fixture.startOrder(.{ .request = .{ .sources = sources, .release = fixture.releaseOf(), .translation = fixture.translation, .original_text = fixture.original_text }, .engine = fixture.engine.path, .folder = fixture.folder });
    }

    fn releaseOf(fixture: *const Fixture) ?*const contract.Release {
        return if (fixture.known) &fixture.release else null;
    }

    /// Makes a folder that holds a translation, for the install to add.
    fn translate(fixture: *Fixture) !void {
        const dir = fixture.engine.tmp.dir;
        try dir.createDirPath(testing.io, "spanish");
        for (translated) |name| {
            const file = try std.fs.path.join(fixture.engine.arena(), &.{ "spanish", name });
            try dir.writeFile(testing.io, .{ .sub_path = file, .data = "made up" });
        }
        fixture.translation = try std.fs.path.join(fixture.engine.arena(), &.{ fixture.engine.folder, "spanish" });
    }

    fn startOrder(fixture: *Fixture, order: contract.Order) !*Install {
        const job: *Install = try .create(testing.allocator, testing.io, null);
        errdefer job.destroy();
        try job.start(installs.run, .{installs.Command{
            .game = &starlancer.game,
            .order = order,
            .engine = "OpenReliant 1.1.0-rc.9",
            .logs = null,
            .completes = fixture.completes,
        }});
        return job;
    }

    /// Starts an install with disc 1 alone, which asks for the other, and waits until it does.
    fn startAsking(fixture: *Fixture, unfinished: bool) !*Install {
        try fixture.engine.reply("install", .{ .stdout = one_disc });
        const job = try fixture.startOrder(.{
            .request = .{ .sources = fixture.sources[0..1], .release = fixture.releaseOf(), .asks = true, .translation = fixture.translation },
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
            .warning => |warning| switch (warning) {
                .without_medium => |medium| try text.print(arena, "without {d} ", .{medium}),
                .without_translation => |failure| fixture.refused = try copyFailure(arena, failure),
            },
            .making => |path| {
                try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, path, .{}));
                job.answer(.noted);
            },
            .left, .held => return error.TestLeftAFolder,
            // Its strings are the job's.
            .ended => |outcome| return .{ text.items, switch (outcome) {
                .done => .done,
                .failed => |failure| .{ .failed = try copyFailure(arena, failure) },
            } },
            .progress, .line, .medium, .whole, .log, .missing, .looked, .passed => {},
        };
    }

    fn copyFailure(arena: Allocator, failure: Failure) !Failure {
        return .{
            .why = switch (failure.why) {
                .gone => |path| .{ .gone = try arena.dupe(u8, path) },
                .not_image => |path| .{ .not_image = try arena.dupe(u8, path) },
                .other_disc => |path| .{ .other_disc = try arena.dupe(u8, path) },
                .lacks => |what| .{ .lacks = .{ .medium = what.medium, .file = try arena.dupe(u8, what.file) } },
                .damaged => |what| .{ .damaged = .{ .medium = what.medium, .after = if (what.after) |file| try arena.dupe(u8, file) else null } },
                .not_translation => |path| .{ .not_translation = try arena.dupe(u8, path) },
                .translation_damaged => |path| .{ .translation_damaged = try arena.dupe(u8, path) },
                .translation_lacks => |what| .{ .translation_lacks = .{ .path = try arena.dupe(u8, what.path), .file = try arena.dupe(u8, what.file) } },
                .translation_unreadable => |what| .{ .translation_unreadable = .{ .path = try arena.dupe(u8, what.path), .err = what.err } },
                else => |why| why,
            },
            .said = if (failure.said) |said| try arena.dupe(u8, said) else null,
        };
    }

    /// Puts a game that was played in the folder, with archives that are whole.
    fn putPlayed(fixture: *Fixture) !void {
        const dir = fixture.engine.tmp.dir;
        try fixture.put(&.{ "resource.hog", "tcachehw.dat", "shipstats.bin", "starlancer.ini", "pilot.sav", "openreliant.log" });
        try dir.createDirPath(testing.io, "game/mods/one");
        for ([_][2][]const u8{ .{ "language.dll", "spanish" }, .{ "ItacLang.dll", "spanish" }, .{ "mods/one/mod.ini", "a mod" }, .{ "cd1.hog", small_archive } }) |file| {
            try dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(fixture.engine.arena(), &.{ "game", file[0] }), .data = file[1] });
        }
    }

    /// Every file and folder in the game's folder with what it holds, but the files `except`.
    fn listGame(fixture: *Fixture, except: []const []const u8) ![]const u8 {
        const arena = fixture.engine.arena();
        var game = try fixture.engine.tmp.dir.openDir(testing.io, "game", .{ .iterate = true });
        defer game.close(testing.io);
        var walker = try game.walk(testing.allocator);
        defer walker.deinit();
        var all: std.ArrayList([]const u8) = .empty;
        while (try walker.next(testing.io)) |entry| {
            for (except) |name| {
                if (std.mem.eql(u8, name, entry.path)) break;
            } else try all.append(arena, try std.fmt.allocPrint(arena, "{s}: {s}\n", .{
                entry.path, if (entry.kind == .directory) "a folder" else try game.readFileAlloc(testing.io, entry.path, arena, .unlimited),
            }));
        }
        std.mem.sort([]const u8, all.items, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.before);
        return std.mem.concat(arena, u8, all.items);
    }

    fn expectFile(fixture: *Fixture, name: []const u8, text: []const u8) !void {
        const path = try std.fs.path.join(fixture.engine.arena(), &.{ "game", name });
        try testing.expectEqualStrings(text, try fixture.engine.tmp.dir.readFileAlloc(testing.io, path, fixture.engine.arena(), .unlimited));
    }

    fn waitNext(job: *Install) !installs.Event {
        for (0..2000) |_| {
            if (job.next()) |event| return event;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }
};

/// An archive without a file, whose header gives its own size.
const small_archive = "BIGF" ++ .{ 0, 0, 0, 16 } ++ .{ 0, 0, 0, 0 } ++ .{ 0, 0, 0, 16 };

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

test "an install that stopped at disc 2 goes on with it alone, when all of disc 1 is there" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.engine.arena();
    const dir = fixture.engine.tmp.dir;
    const both = try std.fmt.allocPrint(arena, "install\n--from\n{s}\n--from\n{s}\n{s}\n", .{ fixture.sources[0].path, fixture.sources[1].path, fixture.folder });
    const second = try std.fmt.allocPrint(arena, "install\n--from\n{s}\n{s}\n", .{ fixture.sources[1].path, fixture.folder });
    try fixture.translate();
    const text = fixture.translation.?;
    const text_alone = try std.fmt.allocPrint(arena, "install\n--translation\n{s}\n{s}\n", .{ text, fixture.folder });
    const Case = struct { whole: []const usize = &.{0}, archive: []const u8 = "ten bytes!", lacks: ?[]const u8 = null, translated: bool = false, expected: []const u8 };
    for ([_]Case{
        .{ .expected = second },
        // The archive may be one of a game that was there before.
        .{ .whole = &.{}, .expected = both },
        // The folder changed since.
        .{ .archive = "ten", .expected = both },
        .{ .lacks = "CD1.HOG", .expected = both },
        .{ .lacks = "resource.hog", .expected = both },
        // The last run adds the translation, after one for disc 2.
        .{ .translated = true, .expected = text_alone },
    }) |case| {
        fixture.translation = if (case.translated) text else null;
        try fixture.put(&whole_game);
        try fixture.put(&.{"CD2.HOG"});
        try dir.writeFile(testing.io, .{ .sub_path = "game/CD1.HOG", .data = case.archive });
        if (case.lacks) |name| try dir.deleteFile(testing.io, try std.fs.path.join(arena, &.{ "game", name }));
        dir.deleteFile(testing.io, "arguments.txt") catch {};
        try fixture.engine.reply("install", .{ .stdout = if (case.expected.ptr == both.ptr) both_discs else second_alone });
        const job = try fixture.startOrder(.{
            .request = .{ .sources = &fixture.sources, .release = fixture.releaseOf(), .translation = fixture.translation },
            .engine = fixture.engine.path,
            .folder = fixture.folder,
            .whole = case.whole,
        });
        defer job.destroy();
        var first_whole = false;
        const outcome = while (true) switch (try Fixture.waitNext(job)) {
            .whole => |medium| first_whole = first_whole or medium == 0,
            .ended => |outcome| break outcome,
            else => {},
        };
        // The next one that stops can still count on it.
        try testing.expect(first_whole);
        if (case.lacks == null) try testing.expect(outcome == .done);
        try testing.expectEqualStrings(case.expected, try fixture.engine.arguments());
    }

    // With one drive, disc 2 is asked for at once.
    try dir.deleteFile(testing.io, "arguments.txt");
    try fixture.engine.reply("install", .{ .stdout = second_alone });
    const job = try fixture.startOrder(.{
        .request = .{ .sources = fixture.sources[0..1], .release = fixture.releaseOf(), .asks = true },
        .engine = fixture.engine.path,
        .folder = fixture.folder,
        .whole = &.{0},
    });
    defer job.destroy();
    while (try Fixture.waitNext(job) != .medium) {}
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "arguments.txt", .{}));
    job.answer(.{ .path = fixture.sources[1].path });
    try testing.expect(try Fixture.waitOutcome(job) == .done);
    try testing.expectEqualStrings(second, try fixture.engine.arguments());

    // And disc 1 may be gone from it, when its archive is whole by its own header.
    for ([_][]const u8{ small_archive, small_archive[0..12] }, [_]bool{ true, false }) |archive, whole| {
        try dir.writeFile(testing.io, .{ .sub_path = "game/CD1.HOG", .data = archive });
        dir.deleteFile(testing.io, "arguments.txt") catch {};
        var copied: contract.MediaSet = .empty;
        copied.set(first_disc);
        const without = try fixture.startOrder(.{
            .request = .{ .sources = fixture.sources[1..], .release = null, .copied = copied },
            .engine = fixture.engine.path,
            .folder = fixture.folder,
            .whole = &.{0},
        });
        defer without.destroy();
        const outcome = try Fixture.waitOutcome(without);
        if (whole) {
            try testing.expect(outcome == .done);
            try testing.expectEqualStrings(second, try fixture.engine.arguments());
        } else {
            try testing.expectEqual(first_disc, outcome.failed.why.needs);
            try testing.expectError(error.FileNotFound, dir.access(testing.io, "arguments.txt", .{}));
        }
    }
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

test "an unknown release is installed by force" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.known = false;
    try fixture.put(&whole_game);
    try fixture.engine.reply("install", .{ .stdout = one_disc });
    _, const outcome = try fixture.play(fixture.sources[0..1]);
    try testing.expect(outcome == .done);
    const given = try std.fmt.allocPrint(fixture.engine.arena(), "install\n--force\n--from\n{s}\n{s}\n", .{ fixture.sources[0].path, fixture.folder });
    try testing.expectEqualStrings(given, try fixture.engine.arguments());
}

const translation_added =
    \\Adding the translation in spanish, which OpenReliant doesn't know.
    \\  LANGUAGE.DLL
    \\  ITACLANG.DLL
    \\
;

test "a translation is added last, in a step of its own" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.engine.arena();
    try fixture.engine.tmp.dir.createDirPath(testing.io, "spanish");
    for ([_][]const u8{ "spanish/language.dll", "spanish/ITACLANG.DLL" }) |file| {
        try fixture.engine.tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = "made up" });
    }
    const translation = try std.fs.path.join(arena, &.{ fixture.engine.folder, "spanish" });
    fixture.translation = translation;
    try fixture.put(&whole_game);
    try fixture.put(&.{"CD2.HOG"});
    try fixture.engine.reply("install", .{ .stdout = both_discs });
    try fixture.engine.reply("translate", .{ .stdout = translation_added });
    const told, const outcome = try fixture.play(&fixture.sources);
    try testing.expect(outcome == .done);
    try testing.expectEqualStrings("[Unpack the game] [Copy disc 1's archive] [Copy disc 2's archive] [Add the translation] 0 2 3 ", told);
    // In a run of its own, so that what is wrong with it costs nothing of the game.
    const given = try std.fmt.allocPrint(arena, "install\n--translation\n{s}\n{s}\n", .{ translation, fixture.folder });
    try testing.expectEqualStrings(given, (try fixture.engine.argumentsOf("translate")).?);
    try testing.expect(std.mem.find(u8, (try fixture.engine.argumentsOf("install")).?, "--translation") == null);

    // A release on one disc has no archive to copy before it.
    fixture.release = .{ .name = "One disc", .one_medium = true };
    try fixture.engine.reply("install", .{ .stdout = unpacked });
    const small, _ = try fixture.play(fixture.sources[0..1]);
    try testing.expectEqualStrings("[Unpack the game] [Add the translation] 0 1 ", small);
}

test "a folder that isn't a translation is refused before anything is copied" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.engine.arena();
    const half = try std.fs.path.join(arena, &.{ fixture.engine.folder, "half" });
    fixture.translation = half;
    try testing.expectEqualStrings(half, (try fixture.play(&fixture.sources))[1].failed.why.gone);
    try fixture.engine.tmp.dir.createDirPath(testing.io, "half");
    try fixture.engine.tmp.dir.writeFile(testing.io, .{ .sub_path = "half/LANGUAGE.DLL", .data = "made up" });
    try testing.expectEqualDeep(
        Failure.Why{ .translation_lacks = .{ .path = half, .file = "ITACLANG.DLL" } },
        (try fixture.play(&fixture.sources))[1].failed.why,
    );
    try testing.expectError(error.FileNotFound, fixture.engine.tmp.dir.access(testing.io, "arguments.txt", .{}));
}

test "a translation's program is given to the installer, and never run" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    // A program that would say that it ran.
    var translation: stand_in.Program = try .create("translation");
    defer translation.destroy();
    fixture.translation = translation.path;
    try fixture.put(&whole_game);
    try fixture.engine.reply("install", .{ .stdout = one_disc });
    try fixture.engine.reply("translate", .{ .stdout = translation_added });
    _, const outcome = try fixture.play(fixture.sources[0..1]);
    try testing.expect(outcome == .done);
    try testing.expect(std.mem.find(u8, (try fixture.engine.argumentsOf("translate")).?, translation.path) != null);
    try testing.io.sleep(.fromMilliseconds(200), .awake);
    for ([_][]const u8{ "arguments.txt", "ended.txt" }) |trace| {
        try testing.expectError(error.FileNotFound, translation.tmp.dir.access(testing.io, trace, .{}));
    }
    // The traces are there when it does run.
    _ = try process.run(translation.arena(), testing.io, &.{translation.path}, .{ .time = .fromSeconds(30), .output = 4096 });
    try testing.expectEqualStrings("", std.mem.trim(u8, try translation.arguments(), "\n"));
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
            try testing.expect(next == .looked);
            try testing.expect(try Fixture.waitNext(job) == .missing);
            try testing.expect(try Fixture.waitOutcome(job) == .done);
            try dir.access(testing.io, "game/CD2.HOG", .{});
        } else {
            try testing.expectEqual(1, next.warning.without_medium);
            try testing.expect(try Fixture.waitOutcome(job) == .done);
            try testing.expectError(error.FileNotFound, dir.access(testing.io, "game/CD2.HOG", .{}));
        }
    }
}

test "with disc 2 asked for, the translation goes to the last run, and an unknown release is forced once" {
    for ([_]bool{ true, false }) |given| {
        var fixture: Fixture = try .init();
        defer fixture.deinit();
        const arena = fixture.engine.arena();
        try fixture.translate();
        fixture.known = false;
        try fixture.put(&whole_game);
        const job = try fixture.startAsking(false);
        defer job.destroy();
        const first = try std.fmt.allocPrint(arena, "install\n--force\n--from\n{s}\n{s}\n", .{ fixture.sources[0].path, fixture.folder });
        try testing.expectEqualStrings(first, try fixture.engine.installs());
        try fixture.put(&.{"CD2.HOG"});
        try fixture.engine.reply("translate", .{ .stdout = translation_added });
        job.answer(if (given) .{ .path = fixture.sources[1].path } else .without);
        var step: usize = 0;
        while (true) switch (try Fixture.waitNext(job)) {
            .step => |index| step = index,
            .passed => |index| try testing.expect(!given and index == 2),
            .ended => |outcome| {
                try testing.expect(outcome == .done);
                break;
            },
            else => {},
        };
        try testing.expectEqual(3, step);
        // OpenReliant leaves a translation out when it adds disc 2, so it isn't given one then.
        const second = if (given) try std.fmt.allocPrint(arena, "install\n--from\n{s}\n{s}\n", .{ fixture.sources[1].path, fixture.folder }) else "";
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s}{s}install\n--translation\n{s}\n{s}\n", .{ first, second, fixture.translation.?, fixture.folder }), try fixture.engine.installs());
    }
}

test "a translation is added to the game that is there without a disc, and after disc 2 alone" {
    for ([_]usize{ 0, 1 }) |count| {
        var fixture: Fixture = try .init();
        defer fixture.deinit();
        const arena = fixture.engine.arena();
        try fixture.translate();
        try fixture.put(&whole_game);
        try fixture.put(&.{"CD2.HOG"});
        try fixture.engine.reply("translate", .{ .stdout = translation_added });
        _, const outcome = try fixture.play(fixture.sources[1..][0..count]);
        try testing.expect(outcome == .done);
        const second = if (count == 1) try std.fmt.allocPrint(arena, "install\n--from\n{s}\n{s}\n", .{ fixture.sources[1].path, fixture.folder }) else "";
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s}install\n--translation\n{s}\n{s}\n", .{ second, fixture.translation.?, fixture.folder }), try fixture.engine.installs());
    }
}

test "leaving disc 2 out leaves no archive cut short by an install before" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const dir = fixture.engine.tmp.dir;
    try fixture.put(&whole_game);
    try fixture.put(&.{"CD2.HOG"});
    try fixture.engine.reply("install", .{ .stdout = one_disc });
    const one = contract.Release{ .name = "One disc", .one_medium = true };
    for ([_]struct { bool, *const contract.Release, bool }{
        // The player put it there.
        .{ false, &fixture.release, true },
        // It came with the one disc.
        .{ true, &one, true },
        .{ true, &fixture.release, false },
    }) |case| {
        const unfinished, const release, const stays = case;
        const job = try fixture.startOrder(.{
            .request = .{ .sources = fixture.sources[0..1], .release = release },
            .engine = fixture.engine.path,
            .folder = fixture.folder,
            .unfinished = unfinished,
        });
        defer job.destroy();
        try testing.expect(try Fixture.waitOutcome(job) == .done);
        try testing.expectEqual(stays, if (dir.access(testing.io, "game/CD2.HOG", .{})) |_| true else |_| false);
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
    // Nor is a game further down, where OpenReliant doesn't look for it.
    var inner = try Io.Dir.cwd().createDirPathOpen(testing.io, try std.fs.path.join(fixture.engine.arena(), &.{ fixture.sources[0].path, "../deep/inner" }), .{});
    defer inner.close(testing.io);
    for (whole_game ++ .{"CD2.HOG"}) |name| try inner.writeFile(testing.io, .{ .sub_path = name, .data = "made up" });
    const top = fixture.folder;
    fixture.folder = try std.fs.path.resolve(fixture.engine.arena(), &.{ top, "../deep" });
    try testing.expectEqual(0, (try fixture.play(&fixture.sources))[1].failed.why.lacks.medium.?);
    fixture.folder = top;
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

test "a translation that is wrong leaves the game installed without it" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.engine.arena();
    try fixture.put(&whole_game);
    try fixture.put(&.{"CD2.HOG"});
    try fixture.engine.reply("install", .{ .stdout = both_discs });
    // One inside a disc's folder, whose path is then in every message too.
    try fixture.engine.tmp.dir.writeFile(testing.io, .{ .sub_path = "one/sk.exe", .data = "made up" });
    const path = try std.fs.path.join(arena, &.{ fixture.sources[0].path, "sk.exe" });
    fixture.translation = path;
    for ([_]struct { []const u8, Failure.Why }{
        .{ "there's no {s}.", .{ .gone = path } },
        .{ "{s} is no translation: it has no ITACLANG.DLL.", .{ .translation_lacks = .{ .path = path, .file = "ITACLANG.DLL" } } },
        .{ "{s} is no translation: it makes no LANGUAGE.DLL.", .{ .translation_lacks = .{ .path = path, .file = "LANGUAGE.DLL" } } },
        .{ "{s} is no translation OpenReliant can read. Name the folder that\nholds its LANGUAGE.DLL and ITACLANG.DLL, or the program that installs it.", .{ .not_translation = path } },
        .{ "{s} is damaged: its LANGUAGE.DLL can't be made.", .{ .translation_damaged = path } },
        .{ "{s} can't be read: AccessDenied", .{ .translation_unreadable = .{ .path = path, .err = error.AccessDenied } } },
        .{ "{s} can't be read: StreamTooLong", .{ .not_translation = path } },
        // These may come once the game's text is half written, which is then put back.
        .{ "{s} can't be read: SomethingNew", .other },
        .{ "the install failed: NoSpaceLeft", .full },
    }) |case| {
        const said = try std.mem.replaceOwned(u8, arena, case[0], "{s}", path);
        try fixture.engine.reply("translate", .{ .stderr = try std.mem.concat(arena, u8, &.{ "openreliant: ", said, "\n" }), .exit = 1 });
        fixture.refused = null;
        _, const outcome = try fixture.play(&fixture.sources);
        try testing.expect(outcome == .done);
        const failure = fixture.refused.?;
        try testing.expectEqualDeep(case[1], failure.why);
        try testing.expectEqualStrings(said, failure.said.?);
    }
}

test "the game keeps its own text when the translation stops halfway" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const dir = fixture.engine.tmp.dir;
    try fixture.translate();
    try fixture.put(&whole_game);
    try fixture.put(&.{"CD2.HOG"});
    try fixture.engine.reply("install", .{ .stdout = both_discs });

    // Where the text can't be set aside, the translation isn't tried, and the game is done all the same.
    try dir.writeFile(testing.io, .{ .sub_path = "game/" ++ aside, .data = "the player's" });
    _, const without = try fixture.play(&fixture.sources);
    try testing.expect(without == .done);
    try testing.expect(fixture.refused.?.why == .unwritable);
    try testing.expectEqual(null, try fixture.engine.argumentsOf("translate"));
    try fixture.expectFile(aside, "the player's");
    try dir.deleteFile(testing.io, "game/" ++ aside);

    // A full disk, once the installer has written half the text.
    try fixture.engine.makes("translate", &.{ .{ "LANGUAGE.DLL", "half" }, .{ "itaclang.dll", "half" } });
    try fixture.engine.reply("translate", .{ .stderr = "openreliant: the install failed: NoSpaceLeft\n", .exit = 1 });
    fixture.refused = null;
    _, const full = try fixture.play(&fixture.sources);
    try testing.expect(full == .done);
    try testing.expectEqual(.full, fixture.refused.?.why);
    try fixture.expectFile("LANGUAGE.DLL", "made");
    // Only the game's own files are put back, and a file the game didn't have stays as it was written.
    try fixture.expectFile("itaclang.dll", "half");
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "game/" ++ aside, .{}));

    // A translation that is added leaves no copy behind.
    try dir.deleteFile(testing.io, "game/itaclang.dll");
    try fixture.engine.makes("translate", &.{ .{ "LANGUAGE.DLL", "slovak" }, .{ "ITACLANG.DLL", "slovak" } });
    try fixture.engine.reply("translate", .{ .stdout = translation_added });
    fixture.refused = null;
    _, const added = try fixture.play(&fixture.sources);
    try testing.expect(added == .done);
    try testing.expectEqual(null, fixture.refused);
    try fixture.expectFile("LANGUAGE.DLL", "slovak");
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "game/" ++ aside, .{}));

    // An install that didn't unpack the game puts back the copy that one before it left, since the text
    // that is there may be half translated.
    try dir.createDirPath(testing.io, "game/" ++ aside);
    try dir.writeFile(testing.io, .{ .sub_path = "game/" ++ aside ++ "/LANGUAGE.DLL", .data = "kept" });
    try fixture.engine.makes("translate", &.{.{ "LANGUAGE.DLL", "half" }});
    try fixture.engine.reply("translate", .{ .stderr = "openreliant: the install failed: SomethingNew\n", .exit = 1 });
    _, const resumed = try fixture.play(fixture.sources[1..]);
    try testing.expect(resumed == .done);
    try fixture.expectFile("LANGUAGE.DLL", "kept");
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "game/" ++ aside, .{}));
}

const second_added =
    \\Adding disc 2's archive from two to the install in game.
    \\  CD2.HOG
    \\
;

test "disc 2 is added to an installed game, and nothing else of it changes" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.completes = true;
    try fixture.putPlayed();
    const before = try fixture.listGame(&.{});
    var lacking: contract.MediaSet = .empty;
    lacking.set(1);
    try testing.expectEqual(lacking, try missing(testing.io, fixture.folder));
    try fixture.engine.makes("install", &.{.{ "CD2.HOG", small_archive }});
    try fixture.engine.reply("install", .{ .stdout = second_added });
    const told, const outcome = try fixture.play(fixture.sources[1..]);
    try testing.expect(outcome == .done);
    try testing.expectEqualStrings("[Copy disc 2's archive] [Put the files in the game's folder] 0 1 ", told);
    try fixture.expectFile("CD2.HOG", small_archive);
    try testing.expectEqualStrings(before, try fixture.listGame(&.{"CD2.HOG"}));
    try testing.expectEqual(contract.MediaSet.empty, try missing(testing.io, fixture.folder));
    // The installer never had the game's own folder.
    try testing.expect(std.mem.find(u8, (try fixture.engine.argumentsOf("install")).?, "launcher.partial") != null);
}

test "an archive that is cut short counts as missing, and is replaced by a whole one" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.completes = true;
    try fixture.putPlayed();
    try fixture.engine.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/cd2.hog", .data = small_archive[0..12] });
    try testing.expect((try missing(testing.io, fixture.folder)).isSet(1));
    try fixture.engine.makes("install", &.{.{ "CD2.HOG", small_archive }});
    try testing.expect((try fixture.play(fixture.sources[1..]))[1] == .done);
    try fixture.expectFile("cd2.hog", small_archive);
    try testing.expectEqual(contract.MediaSet.empty, try missing(testing.io, fixture.folder));
}

test "a translation takes the place of the game's text, and nothing else of it changes" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.completes = true;
    try fixture.putPlayed();
    try fixture.translate();
    const before = try fixture.listGame(&.{ "language.dll", "ItacLang.dll" });
    try fixture.engine.makes("translate", &.{ .{ "LANGUAGE.DLL", "slovak" }, .{ "ITACLANG.DLL", "slovak" } });
    try fixture.engine.reply("translate", .{ .stdout = translation_added });
    const told, const outcome = try fixture.play(&.{});
    try testing.expect(outcome == .done);
    try testing.expectEqualStrings("[Add the translation] [Put the files in the game's folder] 0 1 ", told);
    for ([_][]const u8{ "language.dll", "ItacLang.dll" }) |name| try fixture.expectFile(name, "slovak");
    try testing.expectEqualStrings(before, try fixture.listGame(&.{ "language.dll", "ItacLang.dll" }));
}

test "the game's own text comes back from disc 1, and nothing else of it changes" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.completes = true;
    fixture.original_text = true;
    try fixture.putPlayed();
    const before = try fixture.listGame(&.{ "language.dll", "ItacLang.dll" });
    try fixture.engine.makes("install", &.{
        .{ "resource.hog", "the disc's" }, .{ "tcachehw.dat", "the disc's" }, .{ "shipstats.bin", "the disc's" }, .{ "starlancer.ini", "the disc's" },
        .{ "LANGUAGE.DLL", "original" },   .{ "ITACLANG.DLL", "original" },   .{ "CD1.HOG", "the disc's" },
    });
    try fixture.engine.reply("install", .{ .stdout = one_disc });
    _, const outcome = try fixture.play(fixture.sources[0..1]);
    try testing.expect(outcome == .done);
    for ([_][]const u8{ "language.dll", "ItacLang.dll" }) |name| try fixture.expectFile(name, "original");
    try testing.expectEqualStrings(before, try fixture.listGame(&.{ "language.dll", "ItacLang.dll" }));
    // Its archive comes along for a game that lacks it.
    try fixture.engine.tmp.dir.deleteFile(testing.io, "game/cd1.hog");
    try testing.expect((try fixture.play(fixture.sources[0..1]))[1] == .done);
    try fixture.expectFile("CD1.HOG", "the disc's");
}

test "whatever stops a completion, the game is as it was" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const engine = &fixture.engine;
    fixture.completes = true;
    try fixture.putPlayed();
    // Half of the archive was there already.
    try engine.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/cd2.hog", .data = small_archive[0..12] });
    const before = try fixture.listGame(&.{});
    try fixture.translate();
    const translation = fixture.translation;
    const files = [_][2][]const u8{ .{ "LANGUAGE.DLL", "half" }, .{ "CD1.HOG", "half" }, .{ "CD2.HOG", "half" } };
    try engine.makes("install", &files);
    try engine.makes("translate", &files);

    const Case = struct { sources: []const Request.Source, translation: ?[]const u8 = null, original: bool = false };
    const cases = [_]Case{
        .{ .sources = fixture.sources[1..] },
        .{ .sources = &.{}, .translation = translation },
        .{ .sources = fixture.sources[0..1], .original = true },
    };
    // It fails halfway.
    for ([_][]const u8{ "install", "translate" }) |name| try engine.reply(name, .{ .stderr = "openreliant: the install failed: NoSpaceLeft\n", .exit = 1 });
    for (cases) |case| {
        fixture.translation = case.translation;
        fixture.original_text = case.original;
        try testing.expect((try fixture.play(case.sources))[1].failed.why == .full);
        try testing.expectEqualStrings(before, try fixture.listGame(&.{}));
    }
    // It ends well, and a file isn't there.
    for ([_][]const u8{ "install", "translate" }) |name| {
        try engine.reply(name, .{});
        try engine.makes(name, &.{});
    }
    for (cases) |case| {
        fixture.translation = case.translation;
        fixture.original_text = case.original;
        const why = (try fixture.play(case.sources))[1].failed.why;
        try testing.expect(why == .lacks or why == .translation_lacks);
        try testing.expectEqualStrings(before, try fixture.listGame(&.{}));
    }
    // It is cancelled with a half made file on its stage.
    for ([_][]const u8{ "install", "translate" }) |name| {
        try engine.makes(name, &files);
        try engine.reply(name, .{ .stdout = "  LANGUAGE.DLL\n" });
    }
    try engine.hold();
    for (cases) |case| {
        fixture.translation = case.translation;
        fixture.original_text = case.original;
        const job = try fixture.start(case.sources);
        while (true) switch (try Fixture.waitNext(job)) {
            .making => job.answer(.noted),
            .line => break,
            else => {},
        };
        job.destroy();
        try testing.expectEqualStrings(before, try fixture.listGame(&.{}));
    }
}

test "a translation that is wrong stops a completion before the discs are read" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.completes = true;
    try fixture.putPlayed();
    try fixture.translate();
    const path = fixture.translation.?;
    try fixture.engine.reply("translate", .{ .stderr = try std.fmt.allocPrint(fixture.engine.arena(), "openreliant: {s} is no translation OpenReliant can read. Name\n", .{path}), .exit = 1 });
    try testing.expectEqualStrings(path, (try fixture.play(fixture.sources[1..]))[1].failed.why.not_translation);
    try testing.expectEqual(null, try fixture.engine.argumentsOf("install"));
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
