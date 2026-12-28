//! The mods of one installation, as the launcher shows them: what is in the folder, the order the
//! game's settings give, and what the player changed of it and didn't apply yet. It reads the folder
//! in a job. `launcher.zig` keeps the lists and writes what is applied.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const Change = @import("game_settings.zig").Change;
const hog = @import("hog.zig");
const jobs = @import("job.zig");
const mod_order = @import("mod_order.zig");
const Item = mod_order.Item;
const Status = mod_order.Status;
const mods = @import("mods.zig");
const Description = mods.Description;
const Mod = mods.Mod;
const png = @import("png.zig");
const profile = @import("profile.zig");
const stand_in = @import("stand_in.zig");
const Version = @import("engines.zig").Version;

pub const ModList = struct {
    gpa: Allocator,
    io: Io,
    wake: ?jobs.Wake,
    description: *const Description,
    /// The installation's id.
    id: []const u8,
    /// The job that reads the folder, until it has.
    reading: ?*mods.Reading = null,
    /// The job that read what is shown, which holds it in its memory, and may still compare archives.
    shown: ?*mods.Reading = null,
    listing: mods.Listing = .{},
    /// Why the folder couldn't be read the last time. What was read before stays.
    unread: ?anyerror = null,
    /// Whether the launcher changed the folder since it was read: a mod shown may be gone.
    stale: bool = false,
    /// The version of the engine that `statuses` are for.
    version: ?Version = null,

    /// The order as the file has it, and as the player changed it, with the words of both.
    memory: std.heap.ArenaAllocator,
    base: []const Item = &.{},
    items: []Item = &.{},
    /// Whether the player changed the order, and not only what is on.
    moved: bool = false,

    /// What follows from the above, worked out again at each change.
    results: std.heap.ArenaAllocator,
    statuses: []const Status = &.{},
    conflicts: mod_order.Conflicts = .{},

    /// The name of the mod that the player looks at, kept while it is in the list.
    chosen: ?[]const u8 = null,
    picturing: ?*mods.Picturing = null,
    /// The job that read the picture shown, which holds it.
    pictured: ?*mods.Picturing = null,
    picture: ?png.Picture = null,
    /// Another number for each picture of any list, to tell when it changed.
    picture_number: u32 = 0,

    var pictures: u32 = 0;

    pub fn create(gpa: Allocator, io: Io, wake: ?jobs.Wake, description: *const Description, id: []const u8) Allocator.Error!*ModList {
        const list = try gpa.create(ModList);
        errdefer gpa.destroy(list);
        list.* = .{
            .gpa = gpa,
            .io = io,
            .wake = wake,
            .description = description,
            .id = try gpa.dupe(u8, id),
            .memory = .init(gpa),
            .results = .init(gpa),
        };
        return list;
    }

    pub fn destroy(list: *ModList) void {
        for ([_]?*mods.Reading{ list.reading, list.shown }) |job| if (job) |given| given.destroy();
        for ([_]?*mods.Picturing{ list.picturing, list.pictured }) |job| if (job) |given| given.destroy();
        if (list.chosen) |name| list.gpa.free(name);
        list.memory.deinit();
        list.results.deinit();
        list.gpa.free(list.id);
        list.gpa.destroy(list);
    }

    /// Reads the mods of the game in `game` again. What is shown stays until that is done.
    pub fn refresh(list: *ModList, game: []const u8) (Allocator.Error || Io.ConcurrentError)!void {
        if (list.reading) |reading| reading.destroy();
        list.reading = null;
        // It would read the same archives.
        if (list.shown) |shown| shown.cancel();
        const job: *mods.Reading = try .create(list.gpa, list.io, list.wake);
        errdefer job.destroy();
        const arena = job.arena();
        try job.start(mods.run, .{ list.description, @as([]const u8, try arena.dupe(u8, game)), @as([]const Mod, try arena.dupe(Mod, list.listing.mods)) });
        list.reading = job;
    }

    /// Whether a job still has something to say of what is shown.
    pub fn isBusy(list: *const ModList) bool {
        return list.reading != null or list.picturing != null or list.isChecking();
    }

    /// Stops the jobs, while the list only keeps the player's changes.
    pub fn rest(list: *ModList) void {
        if (list.reading) |reading| reading.destroy();
        list.reading = null;
        if (list.shown) |shown| shown.cancel();
        if (list.picturing) |picturing| picturing.destroy();
        list.picturing = null;
    }

    /// Whether the folder was read, or couldn't be.
    pub fn isRead(list: *const ModList) bool {
        return list.shown != null or list.unread != null;
    }

    /// Whether archives are still compared with their checksum files.
    pub fn isChecking(list: *const ModList) bool {
        return for (list.listing.mods) |mod| {
            if (mod.checksum == .unchecked) break true;
        } else false;
    }

    /// Takes in what the jobs sent. True when the mods were read: `follow` must be called then.
    pub fn update(list: *ModList) Allocator.Error!bool {
        var fresh = false;
        if (list.reading) |reading| while (reading.next()) |event| switch (event) {
            .read => |listing| {
                if (list.shown) |shown| shown.destroy();
                list.shown = reading;
                list.reading = null;
                list.listing = listing;
                list.unread = null;
                list.stale = false;
                fresh = true;
                break;
            },
            .checked => unreachable,
            .failed => |err| {
                list.unread = err;
                list.stale = false;
            },
        };
        if (list.reading) |reading| if (reading.isOver()) {
            reading.destroy();
            list.reading = null;
        };
        var checked = false;
        if (list.shown) |shown| while (shown.next()) |event| switch (event) {
            .read => unreachable,
            .checked => |found| {
                list.listing.mods[found.mod].checksum = found.checksum;
                checked = true;
            },
            // The folder went away since.
            .failed => |err| list.unread = err,
        };
        if (checked and !fresh) try list.workOut();
        if (list.picturing) |picturing| while (picturing.next()) |event| {
            if (list.pictured) |pictured| pictured.destroy();
            list.pictured = picturing;
            list.picturing = null;
            list.picture = event.read;
            list.countPicture();
            break;
        };
        return fresh;
    }

    /// Puts the mods in the order that `document`, the game's settings, gives, played by the engine
    /// `version`. What the player changed and didn't apply stays.
    pub fn follow(list: *ModList, document: *const profile.Document, version: ?Version) Allocator.Error!void {
        {
            var memory: std.heap.ArenaAllocator = .init(list.gpa);
            errdefer memory.deinit();
            const fresh = try mod_order.read(memory.allocator(), list.description, document, list.listing.mods, version);
            const items = try mod_order.carry(memory.allocator(), list.base, list.items, list.moved, fresh);
            list.memory.deinit();
            list.memory = memory;
            list.base = fresh;
            list.items = items;
        }
        list.version = if (version) |running| try copyVersion(list.memory.allocator(), running) else null;
        try list.workOut();
        // The mod the player looks at may be gone, or have another picture.
        try list.choose(if (list.chosenPlace()) |at| list.items[at].name else for (list.items) |item| {
            if (item.mod != null) break item.name;
        } else null);
    }

    fn workOut(list: *ModList) Allocator.Error!void {
        _ = list.results.reset(.retain_capacity);
        const arena = list.results.allocator();
        list.statuses = try mod_order.evaluate(arena, list.description, list.items, list.listing.mods, list.version);
        try list.findConflicts();
    }

    fn findConflicts(list: *ModList) Allocator.Error!void {
        list.conflicts = if (list.chosenPlace()) |at|
            try mod_order.conflicts(list.gpa, list.results.allocator(), list.items, list.statuses, list.listing.mods, at)
        else
            .{};
    }

    /// The mod of an item that is in the folder.
    pub fn modOf(list: *const ModList, item: Item) *const Mod {
        return &list.listing.mods[item.mod.?];
    }

    /// Another mod of the same name as the one at `at`, such as a folder beside an archive. Both load.
    pub fn twin(list: *const ModList, at: usize) ?*const Mod {
        const own = list.modOf(list.items[at]);
        const name = list.description.plainName(own.name);
        for (list.listing.mods) |*mod| {
            if (mod != own and std.ascii.eqlIgnoreCase(list.description.plainName(mod.name), name)) return mod;
        }
        return null;
    }

    /// How many mods the game's screen has no room for, and this one doesn't show either.
    pub fn beyond(list: *const ModList) usize {
        var count: usize = 0;
        for (list.items) |item| count += @intFromBool(item.beyond);
        return count;
    }

    /// Where the mod the player looks at is in the order.
    pub fn chosenPlace(list: *const ModList) ?usize {
        const name = list.chosen orelse return null;
        for (list.items, 0..) |item, at| if (item.mod != null and std.mem.eql(u8, item.name, name)) return at;
        return null;
    }

    /// Makes the mod `name` the one the player looks at, and reads its picture.
    pub fn choose(list: *ModList, name: ?[]const u8) Allocator.Error!void {
        const kept = if (name) |given| try list.gpa.dupe(u8, given) else null;
        const same = kept != null and list.chosen != null and std.mem.eql(u8, kept.?, list.chosen.?);
        if (list.chosen) |old| list.gpa.free(old);
        list.chosen = kept;
        try list.findConflicts();
        // The picture of a mod that was only read again stays until the new one is there.
        if (!same) {
            if (list.pictured) |pictured| pictured.destroy();
            list.pictured = null;
            list.picture = null;
            list.countPicture();
        }
        try list.startPicture();
    }

    fn countPicture(list: *ModList) void {
        pictures +%= 1;
        list.picture_number = pictures;
    }

    fn startPicture(list: *ModList) Allocator.Error!void {
        if (list.picturing) |picturing| picturing.destroy();
        list.picturing = null;
        const at = list.chosenPlace() orelse return;
        const folder = list.listing.folder orelse return;
        const job: *mods.Picturing = try .create(list.gpa, list.io, list.wake);
        errdefer job.destroy();
        const arena = job.arena();
        const mod = list.modOf(list.items[at]);
        // The listing may go before the job does.
        const given: Mod = .{ .name = try arena.dupe(u8, mod.name), .kind = mod.kind, .unreadable = mod.unreadable };
        // Without a thread there is no picture.
        job.start(mods.runPicture, .{ list.description, @as([]const u8, try arena.dupe(u8, folder)), given }) catch return job.destroy();
        list.picturing = job;
    }

    /// Turns the mod `name` on or off, until the changes are applied.
    pub fn toggle(list: *ModList, name: []const u8) Allocator.Error!void {
        if (list.changeable(name)) |at| mod_order.toggle(list.items, at);
        try list.changed();
    }

    /// Moves the mod `name` to where the mod `target` is, which makes room.
    pub fn moveTo(list: *ModList, name: []const u8, target: []const u8) Allocator.Error!void {
        if (list.changeable(name)) |at| if (list.changeable(target)) |to| if (at != to) list.moveFrom(at, to);
        try list.changed();
    }

    fn moveFrom(list: *ModList, at: usize, to: usize) void {
        mod_order.move(list.items, at, to);
        list.moved = true;
    }

    /// Where the mod `name` is, when the player can change it.
    fn changeable(list: *ModList, name: []const u8) ?usize {
        // From the first change, all that can have a line has one.
        mod_order.settle(list.items);
        for (list.items, 0..) |item, at| if (std.mem.eql(u8, item.name, name)) return if (item.canChange()) at else null;
        return null;
    }

    fn changed(list: *ModList) Allocator.Error!void {
        const waiting = for (list.items) |item| {
            if (item.mod == null and !item.listed) break true;
        } else false;
        // Changes that undo each other are none.
        if (!list.hasChanges() and !waiting) return list.cancel();
        try list.workOut();
    }

    /// Whether the player changed what the game would load, and didn't apply it.
    pub fn hasChanges(list: *const ModList) bool {
        return mod_order.differ(list.base, list.items);
    }

    /// Gives up what isn't applied.
    pub fn cancel(list: *ModList) Allocator.Error!void {
        list.items = try list.memory.allocator().dupe(Item, list.base);
        list.moved = false;
        try list.workOut();
    }

    /// What to write in `document` to apply the changes, in `arena`.
    pub fn plan(list: *const ModList, arena: Allocator, document: *const profile.Document) Allocator.Error![]const Change {
        return mod_order.plan(arena, list.description, list.items, document);
    }

    /// The changes were written: nothing is left to carry over.
    pub fn applied(list: *ModList) Allocator.Error!void {
        list.base = try list.memory.allocator().dupe(Item, list.items);
        list.moved = false;
    }
};

fn copyVersion(arena: Allocator, version: Version) Allocator.Error!Version {
    var copied = version;
    if (version.pre) |pre| copied.pre = try arena.dupe(u8, pre);
    if (version.build) |build| copied.build = try arena.dupe(u8, build);
    return copied;
}

const testing = std.testing;

/// The mods of a game in a temporary folder.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    game: []const u8,
    document: profile.Document,
    list: *ModList,

    fn create(settings: []const u8) !Fixture {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const game = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        var document: profile.Document = try .parse(testing.allocator, settings);
        errdefer document.deinit();
        const list: *ModList = try .create(testing.allocator, testing.io, null, &stand_in.mods, "one");
        return .{ .memory = memory, .tmp = tmp, .game = game, .document = document, .list = list };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.list.destroy();
        fixture.document.deinit();
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn addMod(fixture: *Fixture, name: []const u8, files: []const hog.Member) !void {
        const arena = fixture.memory.allocator();
        const path = try std.fs.path.join(arena, &.{ "mods", name });
        if (std.mem.endsWith(u8, name, ".pak")) {
            try fixture.tmp.dir.createDirPath(testing.io, "mods");
            return fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = try hog.build(arena, files) });
        }
        try fixture.tmp.dir.createDirPath(testing.io, path);
        for (files) |file| try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(arena, &.{ path, file.name }), .data = file.data });
    }

    fn read(fixture: *Fixture) !void {
        try fixture.list.refresh(fixture.game);
        for (0..2000) |_| {
            if (try fixture.list.update()) try fixture.list.follow(&fixture.document, null);
            if (!fixture.list.isBusy()) return;
            try testing.io.sleep(.fromMilliseconds(2), .awake);
        }
        return error.TestTimedOut;
    }

    fn expectOrder(fixture: *Fixture, expected: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        for (fixture.list.items) |item| if (item.mod != null) try out.print(fixture.memory.allocator(), "{s}{s} ", .{ if (item.isOn()) "" else "-", item.name });
        try testing.expectEqualStrings(expected, std.mem.trim(u8, out.items, " "));
    }
};

test "changes wait for the player, through another look at the folder" {
    var fixture: Fixture = try .create("[Mods]\nb=1\n");
    defer fixture.destroy();
    const list = fixture.list;
    for ([_][]const u8{ "a", "b", "c.pak" }) |name| try fixture.addMod(name, &.{.{ .name = "ship.shp", .data = "x" }});
    try testing.expect(!list.isRead());
    try fixture.read();
    try fixture.expectOrder("b a c.pak");
    try testing.expectEqualStrings("b", list.chosen.?);
    try testing.expectEqualSlices(usize, &.{ 1, 2 }, list.conflicts.replaced_by);

    try list.moveTo("c.pak", "a");
    try list.toggle("a");
    try testing.expect(list.hasChanges());
    try fixture.expectOrder("b c.pak -a");
    try testing.expectEqualSlices(usize, &.{1}, list.conflicts.replaced_by);
    try fixture.addMod("aa", &.{});
    try fixture.read();
    try fixture.expectOrder("b c.pak -a aa");
    try testing.expectEqualStrings("[Mods]", fixture.document.text()[0..6]);
    try testing.expectEqual(3, (try list.plan(fixture.memory.allocator(), &fixture.document)).len);

    try list.cancel();
    try testing.expect(!list.hasChanges());
    try fixture.expectOrder("b a aa c.pak");
    // What is put back by hand is no change either.
    try list.moveTo("b", "aa");
    try fixture.expectOrder("a aa b c.pak");
    try list.moveTo("b", "a");
    try testing.expect(!list.hasChanges());
    try list.toggle("nothing");
    try testing.expect(!list.hasChanges());
}

test "the mod the player looks at stays, with its picture" {
    var fixture: Fixture = try .create("");
    defer fixture.destroy();
    const list = fixture.list;
    try fixture.addMod("a", &.{});
    try fixture.addMod("b", &.{.{ .name = "mod.png", .data = png.sample }});
    try fixture.addMod("b.pak", &.{.{ .name = "a.shp", .data = "" }});
    try fixture.read();
    try testing.expectEqualStrings("a", list.chosen.?);
    try testing.expectEqual(null, list.picture);
    try list.choose("b");
    try fixture.read();
    try testing.expectEqualStrings("b", list.chosen.?);
    try testing.expectEqual(2, list.picture.?.width);
    try testing.expectEqualStrings("b.pak", list.twin(list.chosenPlace().?).?.name);

    try fixture.tmp.dir.deleteTree(testing.io, "mods/b");
    try fixture.read();
    try testing.expectEqualStrings("a", list.chosen.?);
    try testing.expectEqual(null, list.picture);

    // Without the folder there is nothing, and that is no error. Without the game there is.
    try fixture.tmp.dir.deleteTree(testing.io, "mods");
    try fixture.read();
    try testing.expectEqual(0, list.items.len);
    try testing.expectEqual(null, list.chosen);
    fixture.game = "no/such/folder";
    try fixture.read();
    try testing.expectEqual(error.FileNotFound, list.unread.?);
}

test "a list can go while it is read" {
    var fixture: Fixture = try .create("");
    defer fixture.destroy();
    for ([_][]const u8{ "a.pak", "b" }) |name| try fixture.addMod(name, &.{.{ .name = "mod.png", .data = png.sample }});
    try fixture.list.refresh(fixture.game);
    try fixture.list.refresh(fixture.game);
    fixture.list.destroy();
    fixture.list = try .create(testing.allocator, testing.io, null, &stand_in.mods, "one");
}
