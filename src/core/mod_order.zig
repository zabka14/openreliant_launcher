//! Which mods are on and in what order they load, by OpenReliant's rules, and what the player changes
//! of it. A section of the game's settings has a line for each mod, in the order they load. The mods
//! it doesn't have are on, and load after the others in the order of their names.
//!
//! What the player changes is kept apart from the file until it is applied, and is carried over when
//! the file or the folder of the mods is read again.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Change = @import("game_settings.zig").Change;
const mods = @import("mods.zig");
const Checksum = mods.Checksum;
const Description = mods.Description;
const Mod = mods.Mod;
const profile = @import("profile.zig");
const stand_in = @import("stand_in.zig");
const Version = @import("engines.zig").Version;

const on_value = "1";
const off_value = "0";

/// A mod in the order, or a line of the file for one that isn't in the folder.
pub const Item = struct {
    /// Its name in the folder, or the line's key for one that isn't there.
    name: []const u8,
    value: []const u8 = on_value,
    /// Whether the file has a line for it.
    listed: bool = false,
    /// Its place in the listing. Null for one that isn't in the folder.
    mod: ?usize = null,
    /// Whether it is an archive that was downloaded, by the file: the game then wants its checksum
    /// file.
    downloaded: bool = false,
    /// Whether it comes after the mods that the game's own screen has room for. It loads all the same,
    /// and is left as the file has it.
    beyond: bool = false,

    /// Only this value turns a mod off.
    pub fn isOn(item: Item) bool {
        return !std.mem.eql(u8, item.value, off_value);
    }

    /// Whether the file can have a line for it. Another is always on, and loads after the lines.
    pub fn canBeListed(item: Item) bool {
        return profile.isKey(item.name);
    }

    /// Whether the player can turn it on or off, and move it.
    pub fn canChange(item: Item) bool {
        return item.mod != null and !item.beyond and item.canBeListed();
    }

    /// Whether the file will have a line for it once the changes are applied.
    fn isKept(item: Item) bool {
        if (!item.canBeListed()) return false;
        return item.listed or (item.mod != null and !item.beyond);
    }

    fn is(item: Item, name: []const u8) bool {
        return std.ascii.eqlIgnoreCase(item.name, name);
    }
};

/// Why a mod loads or doesn't.
pub const Status = union(enum) {
    loads,
    off,
    /// The game can't open it.
    unreadable: anyerror,
    /// It needs this version of the engine, which is newer than the installation's.
    engine_too_old: Version,
    /// The archive isn't the one its checksum file is for, or that file can't be used.
    damaged: Checksum,
    /// It was downloaded, and its checksum file is gone.
    checksum_gone,
    needs: struct { name: []const u8, why: Lack },

    pub const Lack = enum {
        missing,
        off,
        /// It loads, but after the mod that needs it.
        after,
        /// It is on, and doesn't load itself.
        failed,
    };

    /// Whether the player should know that the mod won't load.
    pub fn isProblem(status: Status) bool {
        return status != .loads and status != .off;
    }
};

/// The order that `document` gives to the mods in `listing`, as the game would load them. All of it
/// is in `arena`. `version` is the engine's, when it is known.
pub fn read(arena: Allocator, description: *const Description, document: *const profile.Document, listing: []const Mod, version: ?Version) Allocator.Error![]Item {
    var items: std.ArrayList(Item) = .empty;
    var keys: Names = .empty;
    var lines = document.entries(description.order_section);
    while (lines.next()) |line| {
        if (line.key.len == 0) continue;
        const slot = try keys.getOrPut(arena, try std.ascii.allocLowerString(arena, line.key));
        // The first line of a name counts.
        if (slot.found_existing) continue;
        slot.value_ptr.* = items.items.len;
        try items.append(arena, .{ .name = try arena.dupe(u8, line.key), .value = try arena.dupe(u8, line.value), .listed = true });
    }
    const listed = items.items.len;
    // On a system that tells large letters from small ones, two mods can have one line.
    var twins: std.ArrayList(Item) = .empty;
    for (listing, 0..) |mod, at| {
        const recorded = document.get(description.downloaded_section, mod.name) orelse "";
        const place = if (profile.isKey(mod.name)) keys.get(try std.ascii.allocLowerString(arena, mod.name)) else null;
        var item: Item = if (place) |line| items.items[line] else .{ .name = "" };
        const free = item.mod == null;
        item.name = try arena.dupe(u8, mod.name);
        item.mod = at;
        item.downloaded = mod.kind == .archive and recorded.len > 0;
        if (place != null and free) items.items[place.?] = item else if (place != null) try twins.append(arena, item) else try items.append(arena, item);
    }
    std.mem.sort(Item, items.items[listed..], {}, struct {
        fn isBefore(_: void, a: Item, b: Item) bool {
            return std.ascii.lessThanIgnoreCase(a.name, b.name);
        }
    }.isBefore);
    for (twins.items) |twin| {
        const at = for (items.items, 0..) |item, at| {
            if (item.is(twin.name)) break at;
        } else unreachable;
        try items.insert(arena, at + 1, twin);
    }
    try markBeyond(arena, description, items.items, listing, version);
    return items.items;
}

const Names = std.StringHashMapUnmanaged(usize);

/// Marks the mods that the game's screen has no room for. It lists the ones that load first, then
/// the ones that are off, the damaged ones, and the ones that lack another. The mods it can't open
/// or that need a newer engine take no room there.
fn markBeyond(arena: Allocator, description: *const Description, items: []Item, listing: []const Mod, version: ?Version) Allocator.Error!void {
    if (listing.len <= description.most_listed) return;
    const statuses = try evaluate(arena, description, items, listing, version);
    var room = description.most_listed;
    for ([_][]const std.meta.Tag(Status){ &.{.loads}, &.{.off}, &.{ .damaged, .checksum_gone }, &.{.needs} }) |kinds| {
        for (items, statuses) |*item, status| {
            if (item.mod == null or std.mem.findScalar(std.meta.Tag(Status), kinds, status) == null) continue;
            if (room > 0) room -= 1 else item.beyond = true;
        }
    }
}

/// The status of each of `items`, in their order. One that isn't in the folder counts as off.
pub fn evaluate(arena: Allocator, description: *const Description, items: []const Item, listing: []const Mod, version: ?Version) Allocator.Error![]Status {
    const statuses = try arena.alloc(Status, items.len);
    var loaded: std.StringHashMapUnmanaged(void) = .empty;
    for (items, statuses) |item, *status| {
        const mod = &listing[
            item.mod orelse {
                status.* = .off;
                continue;
            }
        ];
        status.* = ownStatus(item, mod, version);
        if (status.* != .loads) continue;
        for (mod.manifest.requires) |needed| {
            if (loaded.contains(try std.ascii.allocLowerString(arena, needed))) continue;
            status.* = .{ .needs = .{ .name = needed, .why = .missing } };
            break;
        }
        if (status.* == .loads) try loaded.put(arena, try std.ascii.allocLowerString(arena, description.plainName(mod.name)), {});
    }
    // What is wrong with the mods that others lack, once it is known which ones load.
    for (statuses) |*status| {
        if (status.* != .needs) continue;
        const needed = status.needs.name;
        for (items, statuses) |other, found| {
            if (other.mod == null or !std.ascii.eqlIgnoreCase(description.plainName(other.name), needed)) continue;
            const why: Status.Lack = switch (found) {
                .loads => .after,
                .off => .off,
                else => .failed,
            };
            // Two mods can have the name: the one that needs least to load tells what to do.
            const best = status.needs.why;
            if (best == .missing or why == .after or (why == .failed and best == .off)) status.needs.why = why;
        }
    }
    return statuses;
}

/// The status of a mod by itself, in the order the game checks.
fn ownStatus(item: Item, mod: *const Mod, version: ?Version) Status {
    if (mod.unreadable) |err| return .{ .unreadable = err };
    if (mod.manifest.engine) |needed| if (version) |running| {
        if (needed.order(running) == .gt) return .{ .engine_too_old = needed };
    };
    if (!item.isOn()) return .off;
    return switch (mod.checksum) {
        .none => if (item.downloaded) .checksum_gone else .loads,
        .unchecked, .matches => .loads,
        .differs, .unreadable, .malformed, .for_another => .{ .damaged = mod.checksum },
    };
}

/// The mods that share files with another: the ones whose files it replaces, and the ones that
/// replace its own, as places in the order.
pub const Conflicts = struct {
    replaces: []const usize = &.{},
    replaced_by: []const usize = &.{},
};

/// The conflicts of the mod at `at`, among the mods that load.
pub fn conflicts(gpa: Allocator, arena: Allocator, items: []const Item, statuses: []const Status, listing: []const Mod, at: usize) Allocator.Error!Conflicts {
    if (statuses[at] != .loads) return .{};
    var own: std.StringHashMapUnmanaged(void) = .empty;
    defer own.deinit(gpa);
    for (listing[items[at].mod.?].files) |file| try own.put(gpa, file, {});
    var before: std.ArrayList(usize) = .empty;
    var after: std.ArrayList(usize) = .empty;
    for (items, statuses, 0..) |item, status, place| {
        if (place == at or status != .loads) continue;
        const shares = for (listing[item.mod.?].files) |file| {
            if (own.contains(file)) break true;
        } else false;
        if (shares) try (if (place < at) &before else &after).append(arena, place);
    }
    return .{ .replaces = before.items, .replaced_by = after.items };
}

/// Turns the mod at `at` on or off. `items` must be in the order `settle` gives.
pub fn toggle(items: []Item, at: usize) void {
    const value = if (items[at].isOn()) off_value else on_value;
    const name = items[at].name;
    // Two mods that share a line are on or off together.
    for (items) |*item| if (item.is(name)) {
        item.value = value;
    };
}

/// Moves the mod at `from` to the place `to`, and the ones between make room.
pub fn move(items: []Item, from: usize, to: usize) void {
    if (from < to) std.mem.rotate(Item, items[from .. to + 1], 1) else std.mem.rotate(Item, items[to .. from + 1], from - to);
}

/// Puts the mods that can't have a line after the others, where they load once the others have one.
/// The first change of the player does it.
pub fn settle(items: []Item) void {
    std.mem.sort(Item, items, {}, struct {
        fn isBefore(_: void, a: Item, b: Item) bool {
            return a.canBeListed() and !b.canBeListed();
        }
    }.isBefore);
}

/// Whether applying `changed` would make the game load the mods otherwise than `base`.
pub fn differ(base: []const Item, changed: []const Item) bool {
    var left: Kept = .{ .items = base };
    var right: Kept = .{ .items = changed };
    while (true) {
        const a = left.next();
        const b = right.next();
        if (a == null or b == null) return a != null or b != null;
        if (!a.?.is(b.?.name) or a.?.isOn() != b.?.isOn()) return true;
    }
}

/// The items that the file will have a line for.
const Kept = struct {
    items: []const Item,
    at: usize = 0,

    fn next(kept: *Kept) ?Item {
        while (kept.at < kept.items.len) {
            const item = kept.items[kept.at];
            kept.at += 1;
            if (item.isKept()) return item;
        }
        return null;
    }
};

/// The player's changes, from `base` to `changed`, made again on `fresh`, which was read since: what
/// something else changed meanwhile stays where the player changed nothing. A mod that went away
/// keeps its place and state, in case it comes back. `moved` says whether the player changed the
/// order too. The result is in `arena`, words included.
pub fn carry(arena: Allocator, base: []const Item, changed: []const Item, moved: bool, fresh: []const Item) Allocator.Error![]Item {
    const base_names = try index(arena, base);
    const changed_names = try index(arena, changed);
    const fresh_names = try index(arena, fresh);
    var result: std.ArrayList(Item) = .empty;
    if (!moved) {
        for (fresh) |item| try result.append(arena, try copyItem(arena, item));
        for (changed) |item| if (!fresh_names.contains(item.name) and isToggled(base, base_names, item)) try result.append(arena, try gone(arena, item));
    } else {
        for (changed) |item| {
            const place = fresh_names.get(item.name) orelse {
                try result.append(arena, try gone(arena, item));
                continue;
            };
            try result.append(arena, try copyItem(arena, fresh[place]));
        }
        for (fresh) |item| if (!changed_names.contains(item.name)) try result.append(arena, try copyItem(arena, item));
    }
    for (result.items) |*item| {
        const own = changed[changed_names.get(item.name) orelse continue];
        if (isToggled(base, base_names, own)) item.value = if (own.isOn()) on_value else off_value;
    }
    // As after any change.
    if (differ(fresh, result.items)) settle(result.items);
    return result.items;
}

/// The places of the names, spelled as they are. Of two items with one name the first counts.
fn index(arena: Allocator, items: []const Item) Allocator.Error!Names {
    var names: Names = .empty;
    for (items, 0..) |item, at| {
        const slot = try names.getOrPut(arena, item.name);
        if (!slot.found_existing) slot.value_ptr.* = at;
    }
    return names;
}

/// Whether the player turned `item` on or off, since `base`.
fn isToggled(base: []const Item, base_names: Names, item: Item) bool {
    // One that isn't in the file any more was kept for that.
    const place = base_names.get(item.name) orelse return true;
    return base[place].isOn() != item.isOn();
}

fn copyItem(arena: Allocator, item: Item) Allocator.Error!Item {
    var copied = item;
    copied.name = try arena.dupe(u8, item.name);
    copied.value = try arena.dupe(u8, item.value);
    return copied;
}

/// `item`, whose mod and line went away.
fn gone(arena: Allocator, item: Item) Allocator.Error!Item {
    var copied = try copyItem(arena, item);
    copied.mod = null;
    copied.listed = false;
    copied.beyond = false;
    return copied;
}

/// What to write in `document` for the game to load the mods as `items` has them, in `arena`: a line
/// for each mod, as the game's own screen writes them. The lines of mods that aren't in the folder
/// stay among them, where the game's screen would drop them.
pub fn plan(arena: Allocator, description: *const Description, items: []const Item, document: *const profile.Document) Allocator.Error![]const Change {
    const section = description.order_section;
    var wanted: std.ArrayList(Item) = .empty;
    var names: std.StringHashMapUnmanaged(void) = .empty;
    var kept: Kept = .{ .items = items };
    while (kept.next()) |item| {
        // Two mods can share a line.
        const slot = try names.getOrPut(arena, try std.ascii.allocLowerString(arena, item.name));
        if (!slot.found_existing) try wanted.append(arena, item);
    }

    var changes: std.ArrayList(Change) = .empty;
    // Lines that are in order already stay where they are, and only the others are written.
    var same: usize = 0;
    var in_order = true;
    var keys: std.StringHashMapUnmanaged(void) = .empty;
    var lines = document.entries(section);
    while (lines.next()) |line| {
        if (line.key.len == 0) continue;
        if ((try keys.getOrPut(arena, try std.ascii.allocLowerString(arena, line.key))).found_existing) continue;
        if (same == wanted.items.len or !wanted.items[same].is(line.key)) {
            in_order = false;
            break;
        }
        const item = wanted.items[same];
        // The line keeps its own spelling of the name, and of a value that means the same.
        if (item.isOn() != (Item{ .name = "", .value = line.value }).isOn()) {
            try changes.append(arena, .{ .section = section, .key = try arena.dupe(u8, line.key), .value = item.value });
        }
        same += 1;
    }
    if (!in_order) {
        changes = .empty;
        same = 0;
        lines = document.entries(section);
        // A line that comes twice goes twice.
        while (lines.next()) |line| if (line.key.len > 0) {
            try changes.append(arena, .{ .section = section, .key = try arena.dupe(u8, line.key), .value = null });
        };
    }
    for (wanted.items[same..]) |item| try changes.append(arena, .{ .section = section, .key = item.name, .value = item.value });
    return changes.items;
}

const testing = std.testing;

/// The mods of a folder and the file of the settings, made by a test.
const Bench = struct {
    memory: std.heap.ArenaAllocator,
    document: profile.Document,
    listing: std.ArrayList(Mod) = .empty,
    version: ?Version = .{ .major = 1, .minor = 1, .patch = 0, .pre = "rc.9" },

    fn init(file: []const u8, names: []const []const u8) !Bench {
        var bench: Bench = .{ .memory = .init(testing.allocator), .document = try .parse(testing.allocator, file) };
        errdefer bench.deinit();
        for (names) |name| try bench.listing.append(bench.arena(), .{ .name = name, .kind = if (std.mem.endsWith(u8, name, ".pak")) .archive else .folder });
        return bench;
    }

    fn deinit(bench: *Bench) void {
        bench.document.deinit();
        bench.memory.deinit();
    }

    fn arena(bench: *Bench) Allocator {
        return bench.memory.allocator();
    }

    fn mod(bench: *Bench, name: []const u8) *Mod {
        for (bench.listing.items) |*one| if (std.mem.eql(u8, one.name, name)) return one;
        unreachable;
    }

    fn needs(bench: *Bench, name: []const u8, requires: []const []const u8) void {
        bench.mod(name).manifest.requires = requires;
    }

    fn order(bench: *Bench) ![]Item {
        return read(bench.arena(), &stand_in.mods, &bench.document, bench.listing.items, bench.version);
    }

    fn statuses(bench: *Bench, items: []const Item) ![]Status {
        return evaluate(bench.arena(), &stand_in.mods, items, bench.listing.items, bench.version);
    }

    /// The names in their order, with a dash before one that is off and a question mark after one that
    /// isn't in the folder.
    fn text(bench: *Bench, items: []const Item) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (items) |item| try out.print(bench.arena(), "{s}{s}{s} ", .{ if (item.isOn()) "" else "-", item.name, if (item.mod == null) "?" else "" });
        return std.mem.trim(u8, out.items, " ");
    }

    fn expectOrder(bench: *Bench, expected: []const u8, items: []const Item) !void {
        try testing.expectEqualStrings(expected, try bench.text(items));
    }

    /// Applies `items`, and gives the file.
    fn apply(bench: *Bench, items: []const Item) ![]const u8 {
        for (try plan(bench.arena(), &stand_in.mods, items, &bench.document)) |change| {
            if (change.value) |value| try bench.document.set(change.section, change.key, value) else try bench.document.remove(change.section, change.key);
        }
        return bench.document.text();
    }

    fn place(items: []const Item, name: []const u8) usize {
        for (items, 0..) |item, at| if (std.mem.eql(u8, item.name, name)) return at;
        unreachable;
    }
};

test "the lines come first, then the other mods by name" {
    var bench: Bench = try .init("[Mods]\nzeta=1\nALPHA=0\ngone=1\nzeta=0\n[Mods]\nbeta=0\n", &.{
        "gamma", "beta.pak", "beta", "Alpha", "zeta", "beta-2", "mod10", "mod2",
    });
    defer bench.deinit();
    try bench.expectOrder("zeta -Alpha gone? beta beta-2 beta.pak gamma mod10 mod2", try bench.order());
}

test "only 0 turns a mod off" {
    var bench: Bench = try .init("[Mods]\na=on\nb=0\nc=\nd=00\ne=\"0\"\n", &.{ "a", "b", "c", "d", "e" });
    defer bench.deinit();
    try bench.expectOrder("a -b c d -e", try bench.order());
}

test "a mod that won't load says why, in the order the game checks" {
    var bench: Bench = try .init("[Mods]\noff=0\nnew-off=0\n[Downloaded]\nweb.pak=somewhere\nplain.pak=\nold=somewhere\n", &.{
        "off", "new-off", "new", "old", "broken.pak", "changed.pak", "web.pak", "plain.pak", "fine.pak",
    });
    defer bench.deinit();
    bench.mod("new").manifest.engine = .{ .major = 1, .minor = 1, .patch = 0 };
    bench.mod("new-off").manifest.engine = .{ .major = 9, .minor = 0, .patch = 0 };
    bench.mod("old").manifest.engine = .{ .major = 1, .minor = 1, .patch = 0, .pre = "rc.9", .build = "later" };
    bench.mod("broken.pak").unreadable = error.WrongSize;
    bench.mod("changed.pak").checksum = .differs;
    bench.mod("fine.pak").checksum = .matches;
    const items = try bench.order();
    const statuses = try bench.statuses(items);
    for ([_]struct { []const u8, std.meta.Tag(Status) }{
        .{ "off", .off },
        // The version is looked at on or off.
        .{ "new-off", .engine_too_old },
        .{ "new", .engine_too_old },
        .{ "old", .loads },
        .{ "broken.pak", .unreadable },
        .{ "changed.pak", .damaged },
        .{ "web.pak", .checksum_gone },
        .{ "plain.pak", .loads },
        .{ "fine.pak", .loads },
    }) |case| try testing.expectEqual(case[1], std.meta.activeTag(statuses[Bench.place(items, case[0])]));
    // One that is off isn't damaged for the game.
    toggle(items, Bench.place(items, "changed.pak"));
    try testing.expectEqual(Status.off, (try bench.statuses(items))[Bench.place(items, "changed.pak")]);
    // Without an engine, no version is too new.
    bench.version = null;
    try testing.expectEqual(Status.loads, (try bench.statuses(items))[Bench.place(items, "new")]);
}

test "a mod that lacks another says what to do about it" {
    var bench: Bench = try .init("[Mods]\nfirst=1\nneeds-off=1\nneeds-after=1\nbase=1\nneeds-base=1\nswitched=0\nlast.pak=1\nchain=1\n", &.{
        "first", "needs-off", "needs-after", "base", "needs-base", "switched", "last.pak", "chain", "needs-none", "both", "both.pak",
    });
    defer bench.deinit();
    bench.needs("first", &.{"nowhere"});
    bench.needs("needs-off", &.{"Switched"});
    bench.needs("needs-after", &.{"LAST"});
    bench.needs("needs-base", &.{ "base", "base" });
    // It needs one that doesn't load.
    bench.needs("chain", &.{ "last", "first" });
    // The name has no extension.
    bench.needs("needs-none", &.{"last.pak"});
    const items = try bench.order();
    const statuses = try bench.statuses(items);
    for ([_]struct { []const u8, []const u8, Status.Lack }{
        .{ "first", "nowhere", .missing },
        .{ "needs-off", "Switched", .off },
        .{ "needs-after", "LAST", .after },
        .{ "chain", "first", .failed },
        .{ "needs-none", "last.pak", .missing },
    }) |case| {
        const needs = statuses[Bench.place(items, case[0])].needs;
        try testing.expectEqualStrings(case[1], needs.name);
        try testing.expectEqual(case[2], needs.why);
    }
    try testing.expectEqual(Status.loads, statuses[Bench.place(items, "needs-base")]);
}

test conflicts {
    var bench: Bench = try .init("", &.{ "a", "b", "c", "d" });
    defer bench.deinit();
    bench.mod("a").files = &.{ "ship.shp", "gun.shp" };
    bench.mod("b").files = &.{ "ship.shp", "ship.shp" };
    bench.mod("c").files = &.{"other.shp"};
    bench.mod("d").files = &.{ "one.shp", "ship.shp" };
    const items = try bench.order();
    const found = try conflicts(testing.allocator, bench.arena(), items, try bench.statuses(items), bench.listing.items, 1);
    try testing.expectEqualSlices(usize, &.{0}, found.replaces);
    try testing.expectEqualSlices(usize, &.{3}, found.replaced_by);
    // Only the mods that load count.
    toggle(items, 0);
    const less = try conflicts(testing.allocator, bench.arena(), items, try bench.statuses(items), bench.listing.items, 1);
    try testing.expectEqual(0, less.replaces.len);
    const off = try conflicts(testing.allocator, bench.arena(), items, try bench.statuses(items), bench.listing.items, 0);
    try testing.expectEqual(0, off.replaced_by.len);
}

test "applying writes a line for each mod, as the game does, and keeps those of absent mods" {
    var bench: Bench = try .init("[Sound]\r\nLoud=1\r\n\r\n[Mods]\r\nzeta=1\r\ngone=0\r\nalpha=1\r\n\r\n[Names]\r\nname00=Ann\r\n", &.{ "alpha", "zeta", "new", "odd=name" });
    defer bench.deinit();
    const base = try bench.order();
    try bench.expectOrder("zeta -gone? alpha new odd=name", base);
    const items = try bench.arena().dupe(Item, base);
    // alpha goes above zeta, past the one that isn't there, then zeta is turned off.
    move(items, 2, 0);
    toggle(items, Bench.place(items, "zeta"));
    try testing.expect(differ(base, items));
    try testing.expectEqualStrings(
        "[Sound]\r\nLoud=1\r\n\r\n[Mods]\r\nalpha=1\r\nzeta=0\r\ngone=0\r\nnew=1\r\n\r\n[Names]\r\nname00=Ann\r\n",
        try bench.apply(items),
    );
    const read_again = try bench.order();
    try bench.expectOrder("alpha -zeta -gone? new odd=name", read_again);
    try testing.expect(!differ(read_again, items));
}

test "a change of state alone leaves the other lines as they are" {
    const before = "[Mods]\n Zeta = on\n; a comment\nalpha=1\nzeta=0\n";
    var bench: Bench = try .init(before, &.{ "alpha", "zeta" });
    defer bench.deinit();
    const items = try bench.order();
    try testing.expectEqual(0, (try plan(bench.arena(), &stand_in.mods, items, &bench.document)).len);
    toggle(items, 1);
    try testing.expectEqualStrings("[Mods]\n Zeta = on\n; a comment\nalpha=0\nzeta=0\n", try bench.apply(items));
}

test "a mod that can't have a line loads after the ones that have" {
    var bench: Bench = try .init("", &.{ "a", "[b", "c", "b =x" });
    defer bench.deinit();
    const items = try bench.order();
    try bench.expectOrder("[b a b =x c", items);
    try testing.expect(!items[0].canChange());
    settle(items);
    try bench.expectOrder("a c [b b =x", items);
    toggle(items, 1);
    try testing.expectEqualStrings("[Mods]\r\na=1\r\nc=0\r\n", try bench.apply(items));
    try bench.expectOrder("a -c [b b =x", try bench.order());
}

test move {
    var bench: Bench = try .init("", &.{ "a", "b", "c", "d" });
    defer bench.deinit();
    const items = try bench.order();
    move(items, 0, 2);
    try bench.expectOrder("b c a d", items);
    move(items, 3, 1);
    try bench.expectOrder("b d c a", items);
    move(items, 1, 1);
    try bench.expectOrder("b d c a", items);
}

test "changes that aren't applied survive what changes meanwhile" {
    var bench: Bench = try .init("[Mods]\na=1\nb=1\nc=1\n", &.{ "a", "b", "c" });
    defer bench.deinit();
    const base = try bench.order();
    const items = try bench.arena().dupe(Item, base);
    // Turned off, in an order that stays the file's.
    toggle(items, 1);

    // The game moved them and turned c off, and a mod came.
    var after: Bench = try .init("[Mods]\nc=0\nb=1\na=1\n", &.{ "a", "b", "c", "aa" });
    defer after.deinit();
    const fresh = try after.order();
    try after.expectOrder("-c -b a aa", try carry(bench.arena(), base, items, false, fresh));

    // Moved by the player too: their order stays, and what is new goes last.
    move(items, 2, 0);
    const reordered = try carry(bench.arena(), base, items, true, fresh);
    try after.expectOrder("-c a -b aa", reordered);
    try testing.expect(differ(fresh, reordered));

    // A mod that goes keeps its change for when it comes back, and isn't written meanwhile.
    var without: Bench = try .init("[Mods]\na=1\n", &.{"a"});
    defer without.deinit();
    const shorter = try without.order();
    const waiting = try carry(bench.arena(), base, items, true, shorter);
    try without.expectOrder("c? a -b?", waiting);
    try testing.expect(!differ(shorter, waiting));
    try testing.expectEqualStrings("[Mods]\na=1\n", try without.apply(waiting));
    try bench.expectOrder("c a -b", try carry(bench.arena(), shorter, waiting, true, base));
    // As it was: nothing is left to apply.
    try testing.expect(!differ(base, try carry(bench.arena(), base, base, false, base)));
}

test "a mod that can't have a line stays after the others when the folder is read again" {
    var bench: Bench = try .init("", &.{ "a", "b=", "c" });
    defer bench.deinit();
    const base = try bench.order();
    try bench.expectOrder("a b= c", try carry(bench.arena(), base, base, false, base));
    const items = try bench.arena().dupe(Item, base);
    settle(items);
    toggle(items, 0);
    try bench.expectOrder("-a c b=", try carry(bench.arena(), base, items, false, base));
}

test "mods past the room of the game's screen are left as they are" {
    var bench: Bench = try .init("[Mods]\noff=0\n", &.{ "off", "a", "b", "c", "d", "broken" });
    defer bench.deinit();
    bench.mod("broken").unreadable = error.NotAnArchive;
    const items = try bench.order();
    // The game has room for 4, and takes the ones that load first.
    for (items) |item| try testing.expectEqual(std.mem.eql(u8, item.name, "off"), item.beyond);
    toggle(items, Bench.place(items, "b"));
    try testing.expectEqualStrings("[Mods]\noff=0\na=1\nb=0\nbroken=1\nc=1\nd=1\n", try bench.apply(items));
}
