//! The media the player gives to install the game from: a field for each that the game's description
//! has. Each file or folder is looked at apart from the interface, and one that belongs in another
//! field goes there. `request` is what an install takes from here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const contract = @import("game.zig");
const Game = contract.Game;
const Drive = @import("drives.zig").Drive;
const jobs = @import("job.zig");
const Options = @import("options.zig").Options;
const stand_in = @import("stand_in.zig");
const strings = @import("strings.zig");
const Value = @import("field.zig").Value;

const Look = jobs.Job(union(enum) { found: Found, failed: anyerror }, void);

const Found = struct {
    what: contract.Inspection,
    /// What `what` is about: the path that was given, or the image that the file there describes.
    path: []const u8,
};

/// What the player gave.
const Given = struct {
    /// Its memory holds the path and what was found, so it is kept once it is over.
    job: *Look,
    path: []const u8,
    /// Null while the launcher looks.
    found: ?contract.Inspection = null,
    /// Whether it is a disc in a drive, which `offer` puts here and takes away.
    in_drive: bool = false,

    fn isMedium(given: Given, medium: usize) bool {
        const found = given.found orelse return false;
        return found == .medium and found.medium.medium == medium;
    }

    /// Whether it waits for the engine to be there.
    fn waits(given: Given) bool {
        const found = given.found orelse return false;
        return found == .nothing and found.nothing == .no_engine;
    }
};

pub const Discs = struct {
    gpa: Allocator,
    io: Io,
    wake: ?jobs.Wake,
    game: *const Game,
    /// One for each of the game's media, in its order.
    fields: []?Given,
    /// What the player asks for beyond the default. `setOption` changes it.
    options: Options,
    /// The media that an install which is resumed had copied whole, and that aren't there any more: such as
    /// the first of two, when there is one drive.
    copied: contract.MediaSet = .empty,
    /// What the player replaced while the launcher looked at it.
    leaving: std.ArrayList(*Look) = .empty,

    /// What a field shows.
    pub const Status = union(enum) {
        empty,
        looking,
        /// What was found, which may be no medium at all.
        found: contract.Inspection,
        /// It is this medium, which its own field holds already.
        twice: usize,
        /// It is this medium, which the install doesn't use.
        unneeded: usize,
    };

    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake, game: *const Game) Allocator.Error!Discs {
        var options: Options = try .init(gpa, game.options);
        errdefer options.deinit();
        const fields = try gpa.alloc(?Given, game.media.len);
        @memset(fields, null);
        return .{ .gpa = gpa, .io = io, .wake = wake, .game = game, .fields = fields, .options = options };
    }

    pub fn deinit(discs: *Discs) void {
        for (discs.fields) |field| if (field) |given| given.job.destroy();
        for (discs.leaving.items) |job| job.destroy();
        discs.leaving.deinit(discs.gpa);
        discs.gpa.free(discs.fields);
        discs.options.deinit();
        discs.* = undefined;
    }

    /// Looks at the file or folder `path`, given for the medium `index`, in place of what was given for
    /// it before. `engine` is the engine's program, or null when there is none to read images with.
    pub fn pick(discs: *Discs, index: usize, path: []const u8, engine: ?[]const u8) Allocator.Error!void {
        const job: *Look = try .create(discs.gpa, discs.io, discs.wake);
        errdefer job.destroy();
        var given: Given = .{ .job = job, .path = try job.arena().dupe(u8, path) };
        const program = if (engine) |program| try job.arena().dupe(u8, program) else null;
        try discs.leaving.ensureUnusedCapacity(discs.gpa, 1);
        job.start(look, .{ discs.game, given.path, program }) catch |err| {
            given.found = .{ .unreadable = err };
        };
        discs.clear(index);
        discs.fields[index] = given;
    }

    /// Forgets all that was given, and puts the options back to their defaults.
    pub fn reset(discs: *Discs) void {
        for (0..discs.fields.len) |index| discs.clear(index);
        discs.options.reset();
        discs.copied = .empty;
    }

    /// Sets the option at `index` of the game's options.
    pub fn setOption(discs: *Discs, index: usize, value: Value) Allocator.Error!void {
        try discs.options.set(index, value);
        // What had no field of its own may have one now.
        var at: usize = 0;
        while (at < discs.fields.len) {
            const found = if (discs.fields[at]) |given| given.found != null else false;
            at = if (found and discs.place(at)) 0 else at + 1;
        }
    }

    /// Whether the install uses the medium `index`, so that its field is shown: not when the player
    /// leaves it out, nor when another medium holds the whole game. What its field holds then stays
    /// there, unused.
    pub fn needs(discs: *const Discs, index: usize) bool {
        if (discs.options.has(.{ .without = index }) or discs.copied.isSet(index)) return false;
        for (discs.fields, 0..) |field, other| {
            const given = field orelse continue;
            if (other == index or !given.isMedium(other)) continue;
            switch (given.found.?.medium.edition) {
                .known => |release| if (release.one_medium) return false,
                .unknown, .untold => {},
            }
        }
        return true;
    }

    /// Empties the field `index`.
    pub fn clear(discs: *Discs, index: usize) void {
        const given = discs.fields[index] orelse return;
        discs.fields[index] = null;
        if (given.found != null) return given.job.destroy();
        // Stopping it may take a moment, which the interface doesn't wait for.
        given.job.cancel();
        discs.leaving.append(discs.gpa, given.job) catch given.job.destroy();
    }

    /// Puts the discs of `drives` in the fields that are empty, and takes away those that aren't in their
    /// drives any more. What the player gave stays, and the folder of a drive counts as the disc in it.
    pub fn offer(discs: *Discs, drives: []const Drive) Allocator.Error!void {
        for (discs.fields, 0..) |field, index| {
            var same: ?Drive = null;
            var other: ?Drive = null;
            for (drives) |drive| {
                if (drive.found != .medium or drive.found.medium.medium != index) continue;
                if (field) |given| if (std.mem.eql(u8, given.path, drive.path)) {
                    same = drive;
                };
                // A release that can be installed goes first.
                if (other == null or (drive.holds(index) and !other.?.holds(index))) other = drive;
            }
            if (field) |given| if (!given.in_drive and same == null) continue;
            if (same orelse other) |drive| try discs.take(drive) else discs.clear(index);
        }
    }

    /// Takes the disc in `drive` for the field of its medium, in place of what that holds.
    pub fn take(discs: *Discs, drive: Drive) Allocator.Error!void {
        const medium = switch (drive.found) {
            .medium => |medium| medium,
            .unreadable, .unmounted => return,
        };
        // It has nothing to do: only its memory is used.
        const job: *Look = try .create(discs.gpa, discs.io, discs.wake);
        errdefer job.destroy();
        const arena = job.arena();
        const given: Given = .{
            .job = job,
            .path = try arena.dupe(u8, drive.path),
            .found = .{ .medium = .{ .medium = medium.medium, .edition = switch (medium.edition) {
                .known, .untold => medium.edition,
                .unknown => |file| .{ .unknown = .{ .file = try arena.dupe(u8, file.file), .size = file.size } },
            } } },
            .in_drive = true,
        };
        discs.clear(medium.medium);
        discs.fields[medium.medium] = given;
    }

    /// Whether the field `index` holds a disc in a drive.
    pub fn isInDrive(discs: *const Discs, index: usize) bool {
        return if (discs.fields[index]) |given| given.in_drive else false;
    }

    /// Whether the install will ask for the medium `index`, which goes in the drive that another one
    /// is in now.
    pub fn isAskedLater(discs: *const Discs, index: usize) bool {
        if (discs.fields[index] != null or !discs.needs(index)) return false;
        if (discs.copied.findFirstSet()) |first| if (index > first) return true;
        const first, _ = discs.firstUsable() orelse return false;
        return index > first and discs.isInDrive(first);
    }

    fn look(job: *Look, game: *const Game, path: []const u8, engine: ?[]const u8) Io.Cancelable!void {
        const found = follow(job, game, path, engine) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            error.OutOfMemory => return job.send(.{ .failed = err }),
        };
        try job.send(.{ .found = found });
    }

    /// Goes from a file that describes a disc to its image, and no further.
    fn follow(job: *Look, game: *const Game, path: []const u8, engine: ?[]const u8) contract.InspectError!Found {
        const what = try game.inspect(job.arena(), job.io, path, engine);
        switch (what) {
            .nothing => |why| switch (why) {
                .description => |description| switch (description) {
                    .image => |image| return .{ .what = try game.inspect(job.arena(), job.io, image, engine), .path = image },
                    .missing, .none => {},
                },
                else => {},
            },
            else => {},
        }
        return .{ .what = what, .path = path };
    }

    /// Takes in what was found since the last call. `engine` is as for `pick`: what waited for one is
    /// looked at again.
    pub fn update(discs: *Discs, engine: ?[]const u8) Allocator.Error!void {
        var left: usize = 0;
        for (discs.leaving.items) |job| {
            while (job.next()) |_| {}
            if (job.isOver()) {
                job.destroy();
            } else {
                discs.leaving.items[left] = job;
                left += 1;
            }
        }
        discs.leaving.shrinkRetainingCapacity(left);

        var index: usize = 0;
        while (index < discs.fields.len) {
            const given = if (discs.fields[index]) |*given| given else {
                index += 1;
                continue;
            };
            if (given.found == null) if (given.job.next()) |event| {
                switch (event) {
                    .found => |found| {
                        given.found = found.what;
                        given.path = found.path;
                    },
                    .failed => |err| given.found = .{ .unreadable = err },
                }
                // What was in the other field may have been found too.
                if (discs.place(index)) {
                    index = 0;
                    continue;
                }
            };
            if (engine != null and given.waits()) try discs.pick(index, given.path, engine);
            index += 1;
        }
    }

    /// Has what the engine's program couldn't be run for looked at again: the engine is another one, or was
    /// repaired.
    pub fn retry(discs: *Discs) void {
        for (discs.fields) |*field| if (field.*) |*given| if (given.found) |found| if (found == .nothing and found.nothing == .no_tool) {
            given.found = .{ .nothing = .no_engine };
        };
    }

    /// Moves what was found in the field `index` to its own, which gives in exchange what it holds.
    /// Returns whether it moved.
    fn place(discs: *Discs, index: usize) bool {
        const found = discs.fields[index].?.found.?;
        if (found != .medium) return false;
        const own = found.medium.medium;
        if (own == index or !discs.needs(own)) return false;
        if (discs.fields[own]) |other| if (other.isMedium(own)) return false;
        std.mem.swap(?Given, &discs.fields[index], &discs.fields[own]);
        // What isn't a medium at all was given for that field alone.
        if (discs.fields[index]) |other| {
            if (other.found) |what| if (what != .medium and !other.waits()) discs.clear(index);
        }
        return true;
    }

    /// The path that the field `index` holds: what was given, or the image that it describes, once the
    /// launcher has found it.
    pub fn pathOf(discs: *const Discs, index: usize) ?[]const u8 {
        return if (discs.fields[index]) |given| given.path else null;
    }

    pub fn status(discs: *const Discs, index: usize) Status {
        const given = discs.fields[index] orelse return .empty;
        const found = given.found orelse return .looking;
        if (found == .medium and found.medium.medium != index) {
            const own = found.medium.medium;
            if (!discs.needs(own)) return .{ .unneeded = own };
            if (discs.fields[own]) |other| if (other.isMedium(own)) return .{ .twice = own };
        }
        return .{ .found = found };
    }

    /// Whether the launcher reads a disc now, with the engine's tools.
    pub fn isLooking(discs: *const Discs) bool {
        for (discs.fields) |field| if (field) |given| if (given.found == null) return true;
        return discs.leaving.items.len > 0;
    }

    /// The first medium of a release that can be installed: its place, and the release, which is null for
    /// one the launcher doesn't know and the player accepts.
    fn firstUsable(discs: *const Discs) ?struct { usize, ?*const contract.Release } {
        for (discs.fields, 0..) |field, index| {
            const given = field orelse continue;
            if (!given.isMedium(index)) continue;
            switch (given.found.?.medium.edition) {
                .known => |release| return .{ index, release },
                .unknown => if (discs.options.has(.unknown_release)) return .{ index, null },
                .untold => {},
            }
        }
        return null;
    }

    /// What to install, made in `arena`: null until every medium that is needed was recognised, or will
    /// be asked for, and while the release is one the launcher doesn't know, unless the player accepts it.
    pub fn request(discs: *const Discs, arena: Allocator) Allocator.Error!?contract.Request {
        const first = discs.firstUsable();
        if (first == null and discs.copied.findFirstSet() == null) return null;
        var asks = false;
        var sources: std.ArrayList(contract.Request.Source) = .empty;
        for (discs.fields, 0..) |field, index| {
            if (!discs.needs(index)) continue;
            const given = field orelse {
                if (!discs.isAskedLater(index)) return null;
                asks = true;
                continue;
            };
            if (!given.isMedium(index)) return null;
            if (given.found.?.medium.edition == .unknown and !discs.options.has(.unknown_release)) return null;
            try sources.append(arena, .{ .medium = index, .path = try arena.dupe(u8, given.path) });
        }
        const translation = discs.options.translation();
        return .{
            .sources = sources.items,
            .release = if (first) |usable| usable[1] else null,
            .asks = asks,
            .copied = discs.copied,
            .translation = if (translation) |path| try arena.dupe(u8, path) else null,
        };
    }

    /// Whether what the field `index` holds can't be used, so that `words` say what is wrong.
    pub fn isWrong(discs: *const Discs, index: usize) bool {
        return switch (discs.status(index)) {
            .empty, .looking => false,
            .twice, .unneeded => true,
            .found => |found| switch (found) {
                .medium => |medium| medium.edition == .unknown and !discs.options.has(.unknown_release),
                .nothing => |why| why != .no_engine,
                .installed => false,
                .missing, .no_folder, .unreadable => true,
            },
        };
    }

    /// Whether every medium that is needed was given, or will be asked for, and nothing was found wrong so
    /// far. Some may still have to be read, by an engine that isn't there yet.
    pub fn arePromising(discs: *const Discs) bool {
        for (discs.fields, 0..) |field, index| {
            if (!discs.needs(index)) continue;
            if (field == null and !discs.isAskedLater(index)) return false;
            const found = discs.status(index);
            if (discs.isWrong(index) or (found == .found and found.found == .installed)) return false;
        }
        return true;
    }

    /// Whether the field `index` holds a medium of a release the launcher doesn't know.
    pub fn isUnknown(discs: *const Discs, index: usize) bool {
        const status_ = discs.status(index);
        return status_ == .found and status_.found == .medium and status_.found.medium.edition == .unknown;
    }

    /// What the field `index` holds, for the player: what it is, or what is wrong with it and what to
    /// do. Null when it is empty.
    pub fn words(discs: *const Discs, arena: Allocator, index: usize) Allocator.Error!?[]const u8 {
        const texts = strings.install;
        const game = discs.game;
        const wanted = game.media[index].name;
        return switch (discs.status(index)) {
            .empty => null,
            .looking => texts.looking,
            .twice => |own| try strings.fill(arena, texts.twice, .{ .medium = game.media[own].name, .wanted = wanted }),
            .unneeded => |own| try strings.fill(arena, texts.unneeded, .{ .medium = game.media[own].name, .wanted = wanted }),
            .found => |found| switch (found) {
                .medium => |medium| try mediumWords(arena, game, medium, discs.options.offers(.unknown_release) and !discs.options.has(.unknown_release)),
                .installed => try strings.fill(arena, texts.installed, .{ .game = game.name }),
                .missing => try strings.fill(arena, texts.folder, .{ .medium = wanted, .game = game.name }),
                .no_folder => texts.gone,
                .unreadable => |err| try strings.fill(arena, texts.unreadable, .{ .reason = strings.reason(err) }),
                .nothing => |why| switch (why) {
                    .no_engine => try strings.fill(arena, texts.no_engine, .{ .engine = game.engine.name }),
                    .no_tool => |tool| try strings.fill(arena, texts.no_tool, .{
                        .program = std.fs.path.basename(tool.program),
                        .reason = strings.reason(tool.err),
                        .engine = game.engine.name,
                    }),
                    .not_image => texts.not_image,
                    .description => |description| switch (description) {
                        .missing => |file| try strings.fill(arena, texts.no_data, .{ .file = file }),
                        .image, .none => texts.description,
                    },
                    .other_disc => try strings.fill(arena, texts.other_disc, .{ .game = game.name }),
                    .damaged => |reason| try strings.fill(arena, texts.damaged, .{ .reason = reason }),
                },
            },
        };
    }
};

/// Which medium it is, for the player. `offers` tells whether an option that is off accepts a release the
/// launcher doesn't know.
fn mediumWords(arena: Allocator, game: *const Game, medium: contract.Medium.Found, offers: bool) Allocator.Error![]const u8 {
    const texts = strings.install;
    const name = game.media[medium.medium].name;
    return switch (medium.edition) {
        .untold => name,
        .known => |release| try strings.fill(arena, texts.known, .{ .medium = name, .release = release.name }),
        .unknown => |file| try strings.fill(arena, if (offers) texts.unknown_offer else texts.unknown, .{
            .medium = name,
            .file = file.file,
            .size = try std.fmt.allocPrint(arena, "{d}", .{file.size}),
        }),
    };
}

/// What the disc in `drive` is, for the player, or why it can't be read.
pub fn driveWords(arena: Allocator, game: *const Game, drive: Drive) Allocator.Error![]const u8 {
    return switch (drive.found) {
        .medium => |medium| mediumWords(arena, game, medium, false),
        .unreadable => |err| strings.fill(arena, strings.drives.unreadable, .{ .reason = strings.reason(err) }),
        .unmounted => strings.drives.unmounted,
    };
}

/// Fields for the stand-in game's two discs, and a folder to make images in.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    discs: Discs,
    engine: ?[]const u8 = "engine",

    fn init() !Fixture {
        return .{
            .memory = .init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .discs = try .init(testing.allocator, testing.io, null, &stand_in.game),
        };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.discs.deinit();
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    /// Gives the field `index` the file `name`, which holds `text`.
    fn give(fixture: *Fixture, index: usize, name: []const u8, text: []const u8) !void {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = text });
        try fixture.discs.pick(index, try fixture.tmp.dir.realPathFileAlloc(testing.io, name, fixture.memory.allocator()), fixture.engine);
    }

    fn settle(fixture: *Fixture) !void {
        for (0..2000) |_| {
            try fixture.discs.update(fixture.engine);
            if (!fixture.discs.isLooking()) return;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    /// Checks the name of the file in each field, and what is said of it.
    fn expect(fixture: *Fixture, expected: [2]?struct { []const u8, []const u8 }) !void {
        for (expected, 0..) |field, index| {
            const path = fixture.discs.pathOf(index);
            const words = try fixture.discs.words(fixture.memory.allocator(), index);
            if (field) |wanted| {
                try testing.expectEqualStrings(wanted[0], std.fs.path.basename(path orelse return error.TestExpectedFile));
                try testing.expectEqualStrings(wanted[1], words.?);
            } else {
                try testing.expectEqual(null, path);
                try testing.expectEqual(null, words);
            }
        }
    }

    fn request(fixture: *Fixture) !?contract.Request {
        return fixture.discs.request(fixture.memory.allocator());
    }
};

test "a disc given in each field is recognised, and makes a request" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.expect(.{ null, null });
    try fixture.give(0, "a", "disc 1");
    try testing.expectEqualStrings("Reading the disc...", (try fixture.discs.words(fixture.memory.allocator(), 0)).?);
    try fixture.settle();
    try fixture.expect(.{ .{ "a", "Disc 1, First release" }, null });
    try testing.expectEqual(null, try fixture.request());
    try fixture.give(1, "b", "disc 2");
    try testing.expectEqual(null, try fixture.request());
    try fixture.settle();
    try fixture.expect(.{ .{ "a", "Disc 1, First release" }, .{ "b", "Disc 2" } });
    const request = (try fixture.request()).?;
    try testing.expectEqualStrings("First release", request.release.?.name);
    try testing.expectEqual(2, request.sources.len);
    for (request.sources, [_][]const u8{ "a", "b" }, 0..) |source, name, medium| {
        try testing.expectEqual(medium, source.medium);
        try testing.expectEqualStrings(name, std.fs.path.basename(source.path));
    }
}

test "a file that describes a disc gives its image" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "a.img", .data = "disc 1" });
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "b.img", .data = "disc 2" });
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "c.img", .data = "something else" });
    // It goes to the field of the disc it describes.
    try fixture.give(1, "a.desc", "describes a.img");
    try fixture.give(0, "b.desc", "describes b.img");
    try fixture.settle();
    try fixture.expect(.{ .{ "a.img", "Disc 1, First release" }, .{ "b.img", "Disc 2" } });
    const request = (try fixture.request()).?;
    for (request.sources, [_][]const u8{ "a.img", "b.img" }) |source, name| {
        try testing.expectEqualStrings(name, std.fs.path.basename(source.path));
    }

    // What is wrong is said of the image.
    try fixture.give(1, "c.desc", "describes c.img");
    try fixture.settle();
    try testing.expectEqualStrings("c.img", std.fs.path.basename(fixture.discs.pathOf(1).?));
    try testing.expectEqual(.not_image, std.meta.activeTag(fixture.discs.status(1).found.nothing));
    try fixture.give(1, "d.desc", "describes gone.img");
    try fixture.settle();
    try fixture.expect(.{ .{ "a.img", "Disc 1, First release" }, .{
        "d.desc",
        "This file only describes the disc, and the data file it needs isn't beside it: gone.img. Put it there, or choose the disc image itself.",
    } });
    // One that describes another, or itself, isn't followed for ever.
    try fixture.give(1, "e.desc", "describes e.desc");
    try fixture.settle();
    try fixture.expect(.{ .{ "a.img", "Disc 1, First release" }, .{
        "e.desc",
        "This file only describes the disc. Choose the data file beside it, such as a .bin or .img file.",
    } });
    try testing.expect(fixture.discs.isWrong(1));
}

test "a disc in the wrong field moves to its own" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(1, "a", "disc 1");
    try fixture.settle();
    try fixture.expect(.{ .{ "a", "Disc 1, First release" }, null });
    // Another one for its field, in the wrong one.
    try fixture.give(0, "b", "disc 2");
    try fixture.settle();
    try fixture.expect(.{ null, .{ "b", "Disc 2" } });

    // Both at once, the wrong way round.
    try fixture.give(0, "c", "disc 2");
    try fixture.give(1, "d", "disc 1");
    try fixture.settle();
    try fixture.expect(.{ .{ "d", "Disc 1, First release" }, .{ "c", "Disc 2" } });
    try testing.expect(try fixture.request() != null);

    // In place of a file that isn't a disc.
    try fixture.give(1, "e", "a letter");
    try fixture.settle();
    try fixture.give(0, "f", "disc 2");
    try fixture.settle();
    try fixture.expect(.{ null, .{ "f", "Disc 2" } });
}

test "a disc that moves leaves what is still being read alone" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(1, "slow", stand_in.disc_waits);
    try fixture.give(0, "b", "disc 2");
    for (0..2000) |_| {
        try fixture.discs.update(fixture.engine);
        if (fixture.discs.status(1) == .found) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try fixture.expect(.{ .{ "slow", "Reading the disc..." }, .{ "b", "Disc 2" } });
    try stand_in.replaceFile(fixture.tmp.dir, "slow", "disc 1");
    try fixture.settle();
    try fixture.expect(.{ .{ "slow", "Disc 1, First release" }, .{ "b", "Disc 2" } });
}

test "the same disc given twice is said to be" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(0, "a", "disc 1");
    try fixture.settle();
    try fixture.give(1, "b", "disc 1");
    try fixture.settle();
    try fixture.expect(.{ .{ "a", "Disc 1, First release" }, .{ "b", "Disc 1 is given twice. Choose Disc 2 here." } });
    try testing.expect(fixture.discs.isWrong(1));
    try testing.expectEqual(null, try fixture.request());
    // The other disc in the first field: each goes to its own.
    try fixture.give(0, "c", "disc 2");
    try fixture.settle();
    try fixture.expect(.{ .{ "b", "Disc 1, First release" }, .{ "c", "Disc 2" } });
}

test "a second file for a field takes the place of the first, even while that is read" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(0, "slow", stand_in.disc_waits);
    const started: Io.Timestamp = .now(testing.io, .awake);
    try fixture.give(0, "a", "disc 1");
    try fixture.settle();
    // The first is stopped, not waited for.
    try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 5);
    try fixture.expect(.{ .{ "a", "Disc 1, First release" }, null });
}

test "what can't be used is said for what it is" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(0, "a", "unknown");
    try fixture.give(1, "b", "disc 2");
    try fixture.settle();
    try fixture.expect(.{ .{ "a", "Disc 1, from a release the launcher doesn't know: its game.cab is 1234 bytes. An advanced option installs from it all the same." }, .{ "b", "Disc 2" } });
    try testing.expect(fixture.discs.isWrong(0));
    try testing.expectEqual(null, try fixture.request());

    const arena = fixture.memory.allocator();
    try fixture.tmp.dir.createDirPath(testing.io, "games");
    const folder = try fixture.tmp.dir.realPathFileAlloc(testing.io, "games", arena);
    try fixture.discs.pick(0, folder, fixture.engine);
    try fixture.settle();
    try fixture.expect(.{ .{ "games", "This folder holds neither Disc 1 nor Stand-in Game. Choose the disc image itself." }, .{ "b", "Disc 2" } });
    // The game itself: an offer, not a mistake.
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "games/game.dat", .data = "" });
    try fixture.discs.pick(0, folder, fixture.engine);
    try fixture.settle();
    try testing.expectEqualStrings(folder, fixture.discs.status(0).found.installed);
    try testing.expect(!fixture.discs.isWrong(0));
    try testing.expectEqual(null, try fixture.request());
}

test "a disc given before the engine is there is read once it is" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    fixture.engine = null;
    try fixture.give(1, "a", "disc 1");
    try fixture.settle();
    try fixture.expect(.{ null, .{ "a", "The launcher needs Stand-in Engine to read the disc, and reads it once Stand-in Engine is there." } });
    try testing.expect(!fixture.discs.isWrong(1));
    fixture.engine = "engine";
    try fixture.settle();
    try fixture.expect(.{ .{ "a", "Disc 1, First release" }, null });
}

test "a release on one disc needs no other" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(1, "a", "whole");
    try fixture.settle();
    try fixture.expect(.{ .{ "a", "Disc 1, Small release" }, null });
    const request = (try fixture.request()).?;
    try testing.expectEqual(1, request.sources.len);
    try testing.expectEqual(0, request.sources[0].medium);
    try testing.expectEqualStrings("Small release", request.release.?.name);
    try testing.expect(!fixture.discs.needs(1));

    // What the other field holds isn't used, whatever it is.
    for ([_][]const u8{ "disc 2", "a letter" }) |text| {
        try fixture.give(1, "b", text);
        try fixture.settle();
        try testing.expectEqual(1, (try fixture.request()).?.sources.len);
    }
    try fixture.give(1, "b", "disc 2");
    try fixture.settle();
    // It is again once the first is of another release.
    try fixture.give(0, "c", "disc 1");
    try fixture.settle();
    try testing.expect(fixture.discs.needs(1));
    try testing.expectEqual(2, (try fixture.request()).?.sources.len);
}

test "an install can leave a disc out" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const option = stand_in.option.without_disc_2;
    try fixture.give(0, "a", "disc 1");
    try fixture.settle();
    try testing.expectEqual(null, try fixture.request());
    try fixture.discs.setOption(option, .{ .toggle = true });
    try testing.expect(!fixture.discs.needs(1));
    try testing.expectEqual(1, (try fixture.request()).?.sources.len);
    // One that is given all the same stays where the player sees it.
    try fixture.give(0, "b", "disc 2");
    try fixture.settle();
    try fixture.expect(.{ .{ "b", "This is Disc 2, which the install leaves out. Choose Disc 1 here." }, null });
    try testing.expect(fixture.discs.isWrong(0));
    try testing.expectEqual(null, try fixture.request());
    try fixture.discs.setOption(option, .{ .toggle = false });
    try fixture.expect(.{ null, .{ "b", "Disc 2" } });
}

test "an unknown release is accepted when the player asks" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(0, "a", "unknown");
    try fixture.give(1, "b", "disc 2");
    try fixture.settle();
    try testing.expect(fixture.discs.isUnknown(0) and !fixture.discs.isUnknown(1));
    try fixture.discs.setOption(stand_in.option.unknown_release, .{ .toggle = true });
    // The size is still there, to report.
    try fixture.expect(.{ .{ "a", "Disc 1, from a release the launcher doesn't know: its game.cab is 1234 bytes." }, .{ "b", "Disc 2" } });
    try testing.expect(!fixture.discs.isWrong(0) and fixture.discs.isUnknown(0));
    const request = (try fixture.request()).?;
    try testing.expectEqual(null, request.release);
    try testing.expectEqual(2, request.sources.len);
    // One that is known is installed as what it is.
    try fixture.give(0, "c", "disc 1");
    try fixture.settle();
    try testing.expectEqualStrings("First release", (try fixture.request()).?.release.?.name);
}

fn inDrive(path: []const u8, medium: usize, edition: contract.Edition) Drive {
    return .{ .path = path, .found = .{ .medium = .{ .medium = medium, .edition = edition } } };
}

const first_release: contract.Edition = .{ .known = &stand_in.releases[0] };

test "discs in two drives are taken, and enough for an install" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.discs.offer(&.{ inDrive("e", 1, .untold), inDrive("d", 0, first_release) });
    try fixture.expect(.{ .{ "d", "Disc 1, First release" }, .{ "e", "Disc 2" } });
    const request = (try fixture.request()).?;
    try testing.expect(!request.asks);
    try testing.expectEqual(2, request.sources.len);
    try testing.expectEqualStrings("e", request.sources[1].path);
}

test "with one drive, the second disc is asked for later" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.discs.offer(&.{inDrive("d", 0, first_release)});
    try testing.expect(fixture.discs.isAskedLater(1));
    const request = (try fixture.request()).?;
    try testing.expect(request.asks);
    try testing.expectEqual(1, request.sources.len);

    // A release on one disc has no other.
    try fixture.discs.offer(&.{inDrive("d", 0, .{ .known = &stand_in.releases[1] })});
    try testing.expect(!fixture.discs.isAskedLater(1));
    try testing.expect(!(try fixture.request()).?.asks);
    // The second disc alone can't start an install.
    try fixture.discs.offer(&.{inDrive("d", 1, .untold)});
    try fixture.expect(.{ null, .{ "d", "Disc 2" } });
    try testing.expectEqual(null, try fixture.request());
    // Nothing asks for a disc that goes with an image.
    try fixture.discs.offer(&.{});
    try fixture.give(0, "a", "disc 1");
    try fixture.settle();
    try testing.expectEqual(null, try fixture.request());
}

test "a disc that leaves its drive leaves its field, and what the player gave stays" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(1, "b", "disc 2");
    try fixture.settle();
    try fixture.discs.offer(&.{ inDrive("d", 0, .{ .unknown = .{ .file = "game.cab", .size = 7 } }), inDrive("e", 0, first_release), inDrive("f", 1, .untold) });
    // The release that can be installed goes first.
    try fixture.expect(.{ .{ "e", "Disc 1, First release" }, .{ "b", "Disc 2" } });
    // The one the player takes stays when another drive changes.
    try fixture.discs.take(inDrive("f", 1, .untold));
    try fixture.discs.offer(&.{ inDrive("e", 0, first_release), inDrive("f", 1, .untold), inDrive("g", 1, .untold) });
    try fixture.discs.offer(&.{ inDrive("d", 1, .untold), inDrive("f", 1, .untold) });
    try fixture.expect(.{ null, .{ "f", "Disc 2" } });
    try fixture.discs.offer(&.{.{ .path = "f", .found = .{ .unreadable = error.InputOutput } }});
    try fixture.expect(.{ null, null });
}

const unknown_release: contract.Edition = .{ .unknown = .{ .file = "game.cab", .size = 1234 } };

test "an unknown release in a drive is installed when the player asks, and its other disc is asked for" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const drives = [_]Drive{inDrive("d", 0, unknown_release)};
    try fixture.discs.offer(&drives);
    try fixture.expect(.{ .{ "d", "Disc 1, from a release the launcher doesn't know: its game.cab is 1234 bytes. An advanced option installs from it all the same." }, null });
    try testing.expect(fixture.discs.isWrong(0) and fixture.discs.isUnknown(0));
    try testing.expect(!fixture.discs.isAskedLater(1));
    try testing.expectEqual(null, try fixture.request());

    try fixture.discs.setOption(stand_in.option.unknown_release, .{ .toggle = true });
    try testing.expect(!fixture.discs.isWrong(0));
    try testing.expect(fixture.discs.isAskedLater(1));
    const request = (try fixture.request()).?;
    try testing.expectEqual(null, request.release);
    try testing.expect(request.asks);
    try testing.expectEqual(1, request.sources.len);
    // One that is known goes first all the same.
    try fixture.discs.offer(&.{});
    try fixture.discs.offer(&.{ drives[0], inDrive("e", 0, first_release) });
    try testing.expectEqualStrings("First release", (try fixture.request()).?.release.?.name);
}

test "a disc that the player leaves out isn't asked for" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const option = stand_in.option.without_disc_2;
    try fixture.discs.setOption(option, .{ .toggle = true });
    // Neither of a release that is known, nor of one that isn't.
    try fixture.discs.setOption(stand_in.option.unknown_release, .{ .toggle = true });
    for ([_]contract.Edition{ first_release, unknown_release }) |edition| {
        try fixture.discs.offer(&.{});
        try fixture.discs.offer(&.{inDrive("d", 0, edition)});
        try testing.expect(!fixture.discs.isAskedLater(1));
        const request = (try fixture.request()).?;
        try testing.expect(!request.asks);
        try testing.expectEqual(1, request.sources.len);
    }
    // One in another drive isn't used either, until the player wants it.
    try fixture.discs.offer(&.{ inDrive("d", 0, first_release), inDrive("e", 1, .untold) });
    try testing.expectEqual(1, (try fixture.request()).?.sources.len);
    try fixture.discs.setOption(option, .{ .toggle = false });
    try testing.expectEqual(2, (try fixture.request()).?.sources.len);
}

test "a drive given as a folder is the disc in it" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.give(0, "d", "disc 1");
    try fixture.settle();
    try testing.expectEqual(null, try fixture.request());
    const path = fixture.discs.pathOf(0).?;
    try fixture.discs.offer(&.{inDrive(try fixture.memory.allocator().dupe(u8, path), 0, first_release)});
    try testing.expect(fixture.discs.isInDrive(0));
    try testing.expect((try fixture.request()).?.asks);
    // It leaves with the disc.
    try fixture.discs.offer(&.{});
    try testing.expectEqual(null, fixture.discs.pathOf(0));
}

test "a folder that holds a disc's files goes with a disc in a drive" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try fixture.discs.offer(&.{inDrive("d", 0, first_release)});
    try fixture.give(1, "b", "disc 2");
    try fixture.settle();
    const request = (try fixture.request()).?;
    try testing.expect(!request.asks);
    try testing.expectEqual(2, request.sources.len);
}
