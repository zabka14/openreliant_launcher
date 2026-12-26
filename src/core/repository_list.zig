//! Changing which repositories of mods a game reads, and in which order: what each change writes in the
//! game's settings file. `catalogue.repositories` reads the list back, by the game's rules.

const std = @import("std");
const Allocator = std.mem.Allocator;

const catalogue = @import("catalogue.zig");
const Description = catalogue.Description;
const Repository = catalogue.Repository;
const Change = @import("game_settings.zig").Change;
const isAddress = @import("fetch.zig").isAddress;
const profile = @import("profile.zig");
const stand_in = @import("stand_in.zig");

/// What the player does with the list. A repository is known by its name.
pub const Edit = union(enum) {
    /// It goes last, so that it takes no mod from those that are there.
    add: Repository,
    remove: []const u8,
    /// Move it to the place of another, which makes room.
    move: struct { name: []const u8, to: []const u8 },
    /// Add the game's official repository back.
    add_official,
};

/// Why a repository can't be added.
pub const Refusal = enum {
    /// The game's settings can't hold the name.
    name_unwritable,
    name_taken,
    /// Neither the launcher nor the game would ask such an address.
    not_address,
};

/// Why `new` can't be added to `listed`. Null when it can.
pub fn refusal(listed: []const Repository, new: Repository) ?Refusal {
    if (!profile.isKey(new.name)) return .name_unwritable;
    if (find(listed, new.name) != null) return .name_taken;
    return if (isAddress(new.url)) null else .not_address;
}

/// The place in `listed` of the repository `name`, in any case.
pub fn find(listed: []const Repository, name: []const u8) ?usize {
    return for (listed, 0..) |one, at| {
        if (std.ascii.eqlIgnoreCase(one.name, name)) break at;
    } else null;
}

/// Whether the game's official repository is in `listed`, under any name.
pub fn hasOfficial(listed: []const Repository, description: Description) bool {
    return for (listed) |one| {
        if (std.mem.eql(u8, one.url, description.default.url)) break true;
    } else false;
}

/// Whether the repository at `from` can go to the place `to`. The lines from the first of the two places
/// on are written again, and one that the file has without a name can't be.
pub fn canMove(listed: []const Repository, from: usize, to: usize) bool {
    if (from == to or @max(from, to) >= listed.len) return false;
    return for (listed[@min(from, to)..]) |one| {
        if (!profile.isKey(one.name)) break false;
    } else true;
}

/// What to write in `document`, the game's settings, for `edit`, in `arena`. Nothing when it can't be
/// done, or is done already. The lines that name no repository stay.
pub fn plan(arena: Allocator, description: Description, document: *const profile.Document, edit: Edit) Allocator.Error![]const Change {
    const listed = try catalogue.repositories(arena, description, document);
    var planned: Plan = .{ .arena = arena, .section = description.section, .document = document };
    const official = description.default;
    switch (edit) {
        .add => |new| {
            if (refusal(listed, new) != null) return &.{};
            // Without the section the game reads the official one, and with it only what it lists.
            if (!planned.hasSection()) try planned.write(official);
            try planned.write(new);
        },
        .remove => |name| {
            if (find(listed, name) == null) return &.{};
            // Writing it first leaves the section there and empty, which is no repository at all.
            if (!planned.hasSection()) {
                try planned.write(official);
                try planned.changes.append(arena, .{ .section = description.section, .key = official.name, .value = null });
            } else try planned.drop(name);
        },
        .move => |move| {
            const from = find(listed, move.name) orelse return &.{};
            const to = find(listed, move.to) orelse return &.{};
            if (!canMove(listed, from, to)) return &.{};
            const wanted = try arena.dupe(Repository, listed);
            const moved = wanted[from];
            if (from < to) {
                @memmove(wanted[from..to], wanted[from + 1 .. to + 1]);
            } else @memmove(wanted[to + 1 .. from + 1], wanted[to..from]);
            wanted[to] = moved;
            const first = @min(from, to);
            for (wanted[first..]) |one| try planned.drop(one.name);
            for (wanted[first..]) |one| try planned.write(one);
        },
        .add_official => {
            if (hasOfficial(listed, description)) return &.{};
            var name = official.name;
            // The player gave the name to another.
            var number: usize = 2;
            while (find(listed, name) != null) : (number += 1) name = try std.fmt.allocPrint(arena, "{s}-{d}", .{ official.name, number });
            try planned.write(.{ .name = name, .url = official.url });
        },
    }
    return planned.changes.items;
}

const Plan = struct {
    arena: Allocator,
    section: []const u8,
    document: *const profile.Document,
    changes: std.ArrayList(Change) = .empty,

    fn hasSection(planned: *const Plan) bool {
        var lines = planned.document.entries(planned.section);
        _ = lines.next();
        return lines.section_end != null;
    }

    /// Has `repository` as the last line, and the only one of its name.
    fn write(planned: *Plan, repository: Repository) Allocator.Error!void {
        try planned.drop(repository.name);
        try planned.changes.append(planned.arena, .{ .section = planned.section, .key = repository.name, .value = repository.url });
    }

    /// Takes out every line of `name`. The game goes by the first, and one left would come in its place.
    fn drop(planned: *Plan, name: []const u8) Allocator.Error!void {
        var lines = planned.document.entries(planned.section);
        while (lines.next()) |line| if (std.ascii.eqlIgnoreCase(line.key, name)) {
            try planned.changes.append(planned.arena, .{ .section = planned.section, .key = try planned.arena.dupe(u8, line.key), .value = null });
        };
    }
};

const testing = std.testing;
const test_description = stand_in.mods.repositories.?;
const official_line = "official=https://mods.example.test/mods.json\r\n";

fn expectEdit(before: []const u8, edit: Edit, after: []const u8) !void {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    var document: profile.Document = try .parse(memory.allocator(), before);
    for (try plan(memory.allocator(), test_description, &document, edit)) |change| {
        if (change.value) |value| try document.set(change.section, change.key, value) else try document.remove(change.section, change.key);
    }
    try testing.expectEqualStrings(after, document.text());
}

test "the first repository added comes after the official one, which the game would leave out" {
    const mine: Edit = .{ .add = .{ .name = "mine", .url = "https://a.test/mods.json" } };
    const line = "mine=https://a.test/mods.json\r\n";
    try expectEdit("[Sound]\r\nMusic=3\r\n", mine, "[Sound]\r\nMusic=3\r\n[Repositories]\r\n" ++ official_line ++ line);
    // A list that is there says what the player wants, even when it is empty.
    try expectEdit("[Repositories]\r\n[Sound]\r\n", mine, "[Repositories]\r\n" ++ line ++ "[Sound]\r\n");
    try expectEdit("[Repositories]\r\nb=https://b.test/\r\n", mine, "[Repositories]\r\nb=https://b.test/\r\n" ++ line);
    // Lines of the name that gave no repository would count before it.
    try expectEdit("[Repositories]\r\nMine=\r\nb=https://b.test/\r\nmine=https://c.test/\r\n", mine, "[Repositories]\r\nb=https://b.test/\r\n" ++ line);
}

test "a repository that is removed leaves the section, even empty" {
    try expectEdit("[Repositories]\r\na=https://a.test/\r\nwords\r\nb=\r\nA=https://c.test/\r\n", .{ .remove = "a" }, "[Repositories]\r\nwords\r\nb=\r\n");
    try expectEdit("[Repositories]\r\na=https://a.test/\r\n[Sound]\r\n", .{ .remove = "a" }, "[Repositories]\r\n[Sound]\r\n");
    // The one that is read without a line of its own.
    try expectEdit("[Sound]\r\nMusic=3", .{ .remove = "official" }, "[Sound]\r\nMusic=3\r\n[Repositories]\r\n");
    try expectEdit("[Sound]\r\n", .{ .remove = "gone" }, "[Sound]\r\n");
}

test "a repository moves to the place of another, and the lines before both stay as they are" {
    const before = "[Repositories]\r\n a = https://a.test/\r\nb=https://b.test/\r\nwords\r\nblank=\r\nc=https://c.test/\r\nB=https://other.test/\r\nd=https://d.test/\r\n";
    try expectEdit(before, .{ .move = .{ .name = "d", .to = "b" } }, "[Repositories]\r\n a = https://a.test/\r\nwords\r\nblank=\r\nd=https://d.test/\r\nb=https://b.test/\r\nc=https://c.test/\r\n");
    try expectEdit(before, .{ .move = .{ .name = "a", .to = "c" } }, "[Repositories]\r\nwords\r\nblank=\r\nb=https://b.test/\r\nc=https://c.test/\r\na=https://a.test/\r\nd=https://d.test/\r\n");
    try expectEdit(before, .{ .move = .{ .name = "a", .to = "gone" } }, before);
    // One without a name can't be written, so nothing goes past it.
    const unnamed = "[Repositories]\r\na=https://a.test/\r\n=https://b.test/\r\nc=https://c.test/\r\nd=https://d.test/\r\n";
    try expectEdit(unnamed, .{ .move = .{ .name = "c", .to = "a" } }, unnamed);
    try expectEdit(unnamed, .{ .move = .{ .name = "d", .to = "c" } }, "[Repositories]\r\na=https://a.test/\r\n=https://b.test/\r\nd=https://d.test/\r\nc=https://c.test/\r\n");
    try expectEdit(unnamed, .{ .remove = "" }, "[Repositories]\r\na=https://a.test/\r\nc=https://c.test/\r\nd=https://d.test/\r\n");
}

test "the official repository can be put back" {
    try expectEdit("[Repositories]\r\n", .add_official, "[Repositories]\r\n" ++ official_line);
    try expectEdit("[Repositories]\r\nofficial=\r\na=https://a.test/\r\n", .add_official, "[Repositories]\r\na=https://a.test/\r\n" ++ official_line);
    // It is there already, under another name or without a line.
    for ([_][]const u8{ "", "[Repositories]\r\nown=https://mods.example.test/mods.json\r\n" }) |same| try expectEdit(same, .add_official, same);
    const taken = "[Repositories]\r\nOfficial=https://a.test/\r\n";
    try expectEdit(taken, .add_official, taken ++ "official-2=https://mods.example.test/mods.json\r\n");
}

test refusal {
    const listed: []const Repository = &.{.{ .name = "Mine", .url = "https://a.test/" }};
    for ([_]struct { []const u8, []const u8, ?Refusal }{
        .{ "other", "https://b.test/mods.json", null },
        .{ "The \u{e9}toiles", "http://localhost:8000/mods.json", null },
        .{ "", "https://b.test/", .name_unwritable },
        .{ "a=b", "https://b.test/", .name_unwritable },
        .{ "[a", "https://b.test/", .name_unwritable },
        .{ "a\nb", "https://b.test/", .name_unwritable },
        .{ "MINE", "https://b.test/", .name_taken },
        .{ "other", "b.test/mods.json", .not_address },
    }) |case| {
        const name, const url, const expected = case;
        try testing.expectEqual(expected, refusal(listed, .{ .name = name, .url = url }));
        if (expected != null) try expectEdit("[Repositories]\r\nMine=https://a.test/\r\n", .{ .add = .{ .name = name, .url = url } }, "[Repositories]\r\nMine=https://a.test/\r\n");
    }
}
