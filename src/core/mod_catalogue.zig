//! The catalogue of mods as the launcher shows it: the repositories that the game shown has, what they
//! offered the last time they were read, the mod that the player looks at, and the pictures of the mods
//! on the screen. `launcher.zig` says when the network may be used.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const catalogues = @import("catalogue.zig");
const Catalogue = catalogues.Catalogue;
const Repository = catalogues.Repository;
const thumbnails = catalogues.thumbnails;
const Description = @import("mods.zig").Description;
const fetch = @import("fetch.zig");
const jobs = @import("job.zig");
const png = @import("png.zig");
const stand_in = @import("stand_in.zig");
const StandInNetwork = @import("stand_in_network.zig").Network;

pub const ModCatalogue = struct {
    gpa: Allocator,
    io: Io,
    wake: ?jobs.Wake,
    /// The repositories of the game shown, with the words of both.
    memory: std.heap.ArenaAllocator,
    repositories: []const Repository = &.{},

    /// The job that reads the repositories, and whether the player asked for it. `pending` are those that
    /// didn't answer yet.
    reading: ?struct { job: *catalogues.Reading, asked: bool, of: u64, pending: []const Repository } = null,
    /// The job that read what is shown, which holds it in its memory, and the repositories it is of. It is
    /// also the one of `reading` while only some of them answered.
    shown: ?struct { job: *catalogues.Reading, of: u64 } = null,
    catalogue: Catalogue = .{},
    /// The repositories that were read last, or that the launcher tried to read.
    tried: ?u64 = null,
    /// The id of the mod that the player looks at.
    chosen: ?[]const u8 = null,

    pictures: [most_pictures]Picture = @splat(.{}),
    /// Counts the times that the screen said what it shows.
    turn: u64 = 0,
    /// Jobs that were cancelled, and may take a while to end.
    leaving: std.ArrayList(*catalogues.Reading) = .empty,
    leaving_pictures: std.ArrayList(*thumbnails.Fetching) = .empty,

    /// More than a screen has room for.
    pub const most_pictures = 48;
    const most_at_once = 4;

    /// The picture of one mod.
    pub const Picture = struct {
        /// The mod's place in the catalogue. Null for one that is free.
        entry: ?usize = null,
        /// Another number for each picture, to tell when it changed.
        number: u32 = 0,
        /// The job that fetches it, and then holds it.
        job: ?*thumbnails.Fetching = null,
        pending: bool = false,
        picture: ?png.Picture = null,
        /// The last turn that it was on the screen.
        seen: u64 = 0,
    };

    pub fn init(gpa: Allocator, io: Io, wake: ?jobs.Wake) ModCatalogue {
        return .{ .gpa = gpa, .io = io, .wake = wake, .memory = .init(gpa) };
    }

    pub fn deinit(own: *ModCatalogue) void {
        if (own.reading) |reading| if (!own.isShown(reading.job)) reading.job.destroy();
        if (own.shown) |shown| shown.job.destroy();
        for (own.pictures) |picture| if (picture.job) |job| job.destroy();
        for (own.leaving.items) |job| job.destroy();
        for (own.leaving_pictures.items) |job| job.destroy();
        own.leaving.deinit(own.gpa);
        own.leaving_pictures.deinit(own.gpa);
        if (own.chosen) |id| own.gpa.free(id);
        own.memory.deinit();
        own.* = undefined;
    }

    /// Takes note of the repositories of the game shown, which it copies. What was read of others isn't
    /// shown any more.
    pub fn follow(own: *ModCatalogue, repositories: []const Repository) Allocator.Error!void {
        if (same(own.repositories, repositories)) return;
        var memory: std.heap.ArenaAllocator = .init(own.gpa);
        errdefer memory.deinit();
        const arena = memory.allocator();
        const kept = try dupe(arena, repositories);
        own.memory.deinit();
        own.memory = memory;
        own.repositories = kept;
        if (own.reading) |reading| if (reading.of != own.mark()) try own.stop();
    }

    fn dupe(arena: Allocator, repositories: []const Repository) Allocator.Error![]const Repository {
        const made = try arena.alloc(Repository, repositories.len);
        for (made, repositories) |*one, given| one.* = .{ .name = try arena.dupe(u8, given.name), .url = try arena.dupe(u8, given.url) };
        return made;
    }

    fn same(a: []const Repository, b: []const Repository) bool {
        if (a.len != b.len) return false;
        for (a, b) |one, other| if (!std.mem.eql(u8, one.name, other.name) or !std.mem.eql(u8, one.url, other.url)) return false;
        return true;
    }

    /// Tells one list of repositories from another.
    fn mark(own: *const ModCatalogue) u64 {
        var hash: std.hash.Wyhash = .init(0);
        for (own.repositories) |repository| for ([_][]const u8{ repository.name, repository.url }) |words| {
            hash.update(std.mem.asBytes(&words.len));
            hash.update(words);
        };
        return hash.final();
    }

    /// Whether the game shown has any repository. Without one there is no catalogue.
    pub fn exists(own: *const ModCatalogue) bool {
        return own.repositories.len > 0;
    }

    /// What the repositories of the game shown offer. Null until they were read.
    pub fn found(own: *const ModCatalogue) ?*const Catalogue {
        const shown = own.shown orelse return null;
        return if (shown.of == own.mark()) &own.catalogue else null;
    }

    /// Whether the repository `name` is one of those of the game shown, and what is shown lacks its mods.
    pub fn isUnread(own: *const ModCatalogue, name: []const u8) bool {
        const catalogue = own.found() orelse return false;
        for (catalogue.failed) |failure| if (std.ascii.eqlIgnoreCase(failure.repository.name, name)) return true;
        for (catalogue.pending) |repository| if (std.ascii.eqlIgnoreCase(repository.name, name)) return true;
        return false;
    }

    pub fn isReading(own: *const ModCatalogue) bool {
        return own.reading != null;
    }

    /// Whether a job still has something to say of what is shown.
    pub fn isBusy(own: *const ModCatalogue) bool {
        for (own.pictures) |picture| if (picture.pending) return true;
        return own.isReading();
    }

    /// Whether the repositories of the game shown weren't read yet, nor tried.
    pub fn isNew(own: *const ModCatalogue) bool {
        return own.exists() and own.tried != own.mark();
    }

    /// Reads the repositories. `asked` says whether the player wants it. What is shown stays until that
    /// is done. `kept` is the folder that keeps the pictures.
    pub fn read(own: *ModCatalogue, network: fetch.Network, description: *const Description, kept: ?[]const u8, asked: bool) (Allocator.Error || Io.ConcurrentError)!void {
        if (!own.exists()) return;
        own.tried = own.mark();
        if (own.reading) |*reading| {
            reading.asked = reading.asked or asked;
            return;
        }
        const job: *catalogues.Reading = try .create(own.gpa, own.io, own.wake);
        errdefer job.destroy();
        const arena = job.arena();
        // The job keeps its own, which outlive the ones of the game shown.
        const from = try dupe(arena, own.repositories);
        try job.start(catalogues.run, .{ network, description, from, if (kept) |folder| @as(?[]const u8, try arena.dupe(u8, folder)) else null });
        own.reading = .{ .job = job, .asked = asked, .of = own.mark(), .pending = from };
    }

    /// Stops what the launcher reads by itself, and has it read again once it may.
    pub fn stopLooking(own: *ModCatalogue) Allocator.Error!void {
        const reading = own.reading orelse return;
        if (!reading.asked) try own.stop();
    }

    /// Stops reading because the player wants it. What came stays, and nothing is read again by itself.
    pub fn cancel(own: *ModCatalogue) Allocator.Error!void {
        if (own.reading == null) return;
        const tried = own.tried;
        try own.stop();
        own.tried = tried;
    }

    fn stop(own: *ModCatalogue) Allocator.Error!void {
        const reading = own.reading.?;
        own.reading = null;
        own.tried = null;
        // What is shown is in its memory.
        if (own.isShown(reading.job)) reading.job.cancel() else try own.letGo(reading.job);
    }

    /// Whether what is shown is in the memory of `job`.
    fn isShown(own: *const ModCatalogue, job: *const catalogues.Reading) bool {
        return if (own.shown) |shown| shown.job == job else false;
    }

    /// Lets go of a job that may take a while to end.
    fn letGo(own: *ModCatalogue, job: *catalogues.Reading) Allocator.Error!void {
        try own.leaving.ensureUnusedCapacity(own.gpa, 1);
        job.cancel();
        own.leaving.appendAssumeCapacity(job);
    }

    /// Whether every repository answered for what is shown.
    pub fn isWhole(own: *const ModCatalogue) bool {
        return if (own.found()) |catalogue| catalogue.pending.len == 0 else false;
    }

    /// Shows what `reading` read so far. What is whole stays until the new one is whole too.
    fn take(own: *ModCatalogue, given: Catalogue) Allocator.Error!void {
        const reading = &own.reading.?;
        reading.pending = given.pending;
        const whole = given.pending.len == 0;
        if (!whole and own.isWhole()) return;
        try own.forgetPictures();
        if (own.shown) |shown| if (shown.job != reading.job) try own.letGo(shown.job);
        own.shown = .{ .job = reading.job, .of = reading.of };
        own.catalogue = given;
        if (whole) own.reading = null;
        // The mod that the player looked at may be in a list that didn't come yet.
        if (own.chosenPlace() == null and (whole or own.chosen == null)) try own.choose(if (given.entries.len > 0) given.entries[0].id else null);
    }

    /// Takes in what the jobs sent.
    pub fn update(own: *ModCatalogue) Allocator.Error!void {
        while (own.reading) |reading| switch (reading.job.next() orelse break) {
            .read => |catalogue| try own.take(catalogue),
            .failed => |err| return err,
        };
        if (own.reading) |reading| if (reading.job.isOver()) {
            own.reading = null;
            if (!own.isShown(reading.job)) reading.job.destroy();
        };
        for (&own.pictures) |*picture| if (picture.pending) if (picture.job.?.next()) |event| {
            picture.picture = event.read;
            picture.number = nextNumber();
            picture.pending = false;
        };
        drop(&own.leaving);
        drop(&own.leaving_pictures);
    }

    /// Lets go of the jobs that have ended.
    fn drop(leaving: anytype) void {
        var at = leaving.items.len;
        while (at > 0) {
            at -= 1;
            const job = leaving.items[at];
            while (job.next()) |_| {}
            if (!job.isOver()) continue;
            job.destroy();
            _ = leaving.swapRemove(at);
        }
    }

    /// The place of the mod that the player looks at in what is shown.
    pub fn chosenPlace(own: *const ModCatalogue) ?usize {
        const catalogue = own.found() orelse return null;
        return catalogue.find(own.chosen orelse return null);
    }

    pub fn choose(own: *ModCatalogue, id: ?[]const u8) Allocator.Error!void {
        const kept = if (id) |given| try own.gpa.dupe(u8, given) else null;
        if (own.chosen) |old| own.gpa.free(old);
        own.chosen = kept;
    }

    /// Has the pictures of the mods at `places` fetched, which are on the screen, a few at a time. Each
    /// call is a turn: the ones that were seen the longest ago make room.
    pub fn fetchPictures(own: *ModCatalogue, network: fetch.Network, kept: ?[]const u8, places: []const usize) Allocator.Error!void {
        const catalogue = own.found() orelse return;
        own.turn += 1;
        for (places) |place| if (own.pictureOf(place)) |picture| {
            picture.seen = own.turn;
        };
        for (places) |place| {
            if (catalogue.entries[place].thumbnail == null or own.pictureOf(place) != null) continue;
            var running: usize = 0;
            var oldest = &own.pictures[0];
            for (&own.pictures) |*picture| {
                running += @intFromBool(picture.pending);
                // One that is on its way comes soon.
                if (!picture.pending and (oldest.pending or picture.seen < oldest.seen)) oldest = picture;
            }
            if (running >= most_at_once or oldest.pending or oldest.seen == own.turn) return;
            const job: *thumbnails.Fetching = try .create(own.gpa, own.io, own.wake);
            errdefer job.destroy();
            const folder = if (kept) |path| try job.arena().dupe(u8, path) else null;
            // The catalogue may go before the job does.
            const entry = &catalogue.entries[place];
            var given = entry.*;
            given.thumbnail = try job.arena().dupe(u8, entry.thumbnail.?);
            // Without a thread there is no picture.
            job.start(thumbnails.run, .{ network, given, @as(?[]const u8, folder) }) catch return job.destroy();
            if (oldest.job) |old| old.destroy();
            oldest.* = .{ .entry = place, .number = nextNumber(), .job = job, .pending = true, .seen = own.turn };
        }
    }

    /// The picture of the mod at `place`, once it was asked for.
    fn pictureOf(own: *ModCatalogue, place: usize) ?*Picture {
        for (&own.pictures) |*picture| if (picture.entry == place) return picture;
        return null;
    }

    fn forgetPictures(own: *ModCatalogue) Allocator.Error!void {
        try own.leaving_pictures.ensureUnusedCapacity(own.gpa, own.pictures.len);
        for (&own.pictures) |*picture| {
            if (picture.job) |job| {
                job.cancel();
                own.leaving_pictures.appendAssumeCapacity(job);
            }
            picture.* = .{ .number = nextNumber() };
        }
    }

    var numbers: u32 = 0;

    fn nextNumber() u32 {
        numbers +%= 1;
        return numbers;
    }
};

const testing = std.testing;

const Fixture = struct {
    network: StandInNetwork,
    own: ModCatalogue,

    fn init(fixture: *Fixture) void {
        fixture.* = .{ .network = .init(), .own = .init(testing.allocator, testing.io, null) };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.own.deinit();
        fixture.network.deinit();
    }

    /// Puts a list of `count` mods, each with a picture, at `url`.
    fn put(fixture: *Fixture, url: []const u8, count: usize) !void {
        const arena = fixture.network.arena();
        const digest: [64]u8 = @splat('0');
        var out: std.ArrayList(u8) = .empty;
        for (0..count) |index| {
            const picture = try std.fmt.allocPrint(arena, "https://a.test/{d}.png", .{index});
            try fixture.network.put(picture, .{ .bytes = png.sample });
            try out.print(arena, "{s}{{\"id\":\"mod{d:0>3}\",\"size\":1,\"archive\":\"x\",\"sha256\":\"{s}\",\"thumbnail\":\"{s}\"}}", .{ if (index > 0) "," else "", index, &digest, picture });
        }
        try fixture.network.put(url, .{ .bytes = try std.fmt.allocPrint(arena, "{{\"mods\":[{s}]}}", .{out.items}) });
    }

    fn look(fixture: *Fixture, asked: bool) !void {
        try fixture.own.read(fixture.network.network(), &stand_in.mods, null, asked);
    }

    fn settle(fixture: *Fixture) !void {
        for (0..2000) |_| {
            try fixture.own.update();
            if (!fixture.own.isBusy() and fixture.own.leaving.items.len == 0 and fixture.own.leaving_pictures.items.len == 0) return;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }
};

const first: []const Repository = &.{.{ .name = "one", .url = "https://one.test/" }};
const second: []const Repository = &.{.{ .name = "two", .url = "https://two.test/" }};

test "what is shown is of the repositories of the game shown" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const own = &fixture.own;
    try fixture.put("https://one.test/", 2);
    try fixture.put("https://two.test/", 1);
    try fixture.look(true);
    try testing.expect(!own.exists() and !own.isReading());

    try own.follow(first);
    try testing.expect(own.isNew());
    try fixture.look(false);
    try testing.expect(!own.isNew());
    try testing.expectEqual(null, own.found());
    try fixture.settle();
    try testing.expectEqual(2, own.found().?.entries.len);
    try testing.expectEqual(0, own.chosenPlace().?);
    try own.choose("MOD001");
    try testing.expectEqual(1, own.chosenPlace().?);
    // Reading again keeps the choice.
    try fixture.look(true);
    try fixture.settle();
    try testing.expectEqual(1, own.chosenPlace().?);

    // Another game, whose repositories are read while the first comes back.
    try own.follow(second);
    try testing.expect(own.isNew() and own.found() == null);
    try fixture.look(false);
    try own.follow(first);
    try testing.expect(!own.isReading());
    try fixture.settle();
    try testing.expectEqual(2, own.found().?.entries.len);
    try own.follow(&.{});
    try testing.expect(!own.exists() and own.found() == null);
}

test "a repository that answered is shown while another is awaited, until the player stops that" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const own = &fixture.own;
    try fixture.put("https://one.test/", 2);
    try fixture.network.put("https://two.test/", .{ .stays = "{" });
    try own.follow(&.{ first[0], second[0] });
    try fixture.look(true);
    for (0..2000) |_| {
        try own.update();
        if (own.found() != null) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try testing.expectEqual(2, own.found().?.entries.len);
    try testing.expect(own.isReading() and !own.isWhole());
    try testing.expectEqualStrings("two", own.reading.?.pending[0].name);
    try testing.expect(own.isUnread("TWO") and !own.isUnread("one"));
    try own.cancel();
    try testing.expect(!own.isReading() and !own.isNew() and own.isUnread("two"));
    try testing.expectEqual(2, own.found().?.entries.len);

    // Read again, whole this time, then what is whole stays until the rest came.
    try fixture.put("https://two.test/", 3);
    try fixture.look(true);
    try fixture.settle();
    try testing.expect(own.isWhole());
    try testing.expectEqual(3, own.found().?.entries.len);
    try fixture.network.put("https://two.test/", .{ .stays = "{" });
    fixture.network.waiting.reset();
    try fixture.look(true);
    try fixture.network.waiting.wait(testing.io);
    for (0..200) |_| {
        try own.update();
        if (own.reading.?.pending.len == 1) break;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    try testing.expect(own.isWhole() and own.found().?.entries.len == 3);
    try own.cancel();
    try fixture.settle();
    try testing.expect(own.isWhole());
}

test "what the launcher reads by itself stops, and what the player asked for goes on" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const own = &fixture.own;
    try fixture.network.put("https://one.test/", .{ .stays = "{" });
    try own.follow(first);
    try fixture.look(false);
    try fixture.network.waiting.wait(testing.io);
    try own.stopLooking();
    try testing.expect(!own.isReading() and own.isNew());
    try fixture.settle();
    fixture.network.waiting.reset();
    try fixture.look(false);
    try fixture.look(true);
    try fixture.network.waiting.wait(testing.io);
    try own.stopLooking();
    try testing.expect(own.isReading());
    try testing.expectEqual(2, fixture.network.asked.items.len);
}

test "the pictures on the screen are fetched, and make room for others" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const own = &fixture.own;
    const count = ModCatalogue.most_pictures + 10;
    try fixture.put("https://one.test/", count);
    try own.follow(first);
    try fixture.look(true);
    try fixture.settle();
    var places: [count]usize = undefined;
    for (&places, 0..) |*place, index| place.* = index;
    const network = fixture.network.network();
    for (0..count) |_| {
        try own.fetchPictures(network, null, places[0..ModCatalogue.most_pictures]);
        try fixture.settle();
    }
    for (places[0..ModCatalogue.most_pictures]) |place| try testing.expect(own.pictureOf(place).?.picture != null);
    // More than there is room for changes nothing.
    try own.fetchPictures(network, null, &places);
    try testing.expectEqual(1 + ModCatalogue.most_pictures, fixture.network.asked.items.len);
    try own.fetchPictures(network, null, places[count - 2 ..]);
    try fixture.settle();
    try testing.expect(own.pictureOf(count - 1).?.picture != null);
    try testing.expectEqual(null, own.pictureOf(0));
    // Another catalogue has others.
    try fixture.look(true);
    try fixture.settle();
    try testing.expectEqual(null, own.pictureOf(count - 1));
}
