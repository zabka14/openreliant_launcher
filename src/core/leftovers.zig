//! The folders of copies, and of what is added to a game, that aren't whole yet, which the settings name from before each is made
//! until it is gone. One that is still named as the launcher starts was left by a launcher that was
//! stopped, or couldn't be removed.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Settings = @import("settings.zig").Settings;

pub const Leftover = struct { id: []const u8, folder: []const u8 };

const section_kind = "Copy";
const key_folder = "Folder";

/// Names `folder` in the settings, and returns the id of its entry, in `arena`.
pub fn note(settings: *Settings, arena: Allocator, folder: []const u8) ![]const u8 {
    const id = try settings.newId(arena, section_kind, "copy");
    try settings.file.set(try Settings.sectionOf(arena, section_kind, id), key_folder, folder);
    return id;
}

pub fn forget(settings: *Settings, id: []const u8) Allocator.Error!void {
    const section = try Settings.sectionOf(settings.file.gpa, section_kind, id);
    defer settings.file.gpa.free(section);
    try settings.file.removeSection(section);
}

/// Every one the settings name, in `arena`.
pub fn all(settings: *const Settings, arena: Allocator) Allocator.Error![]const Leftover {
    var found: std.ArrayList(Leftover) = .empty;
    var ids = settings.list(section_kind);
    while (ids.next()) |id| {
        const folder = settings.file.get(try Settings.sectionOf(arena, section_kind, id), key_folder) orelse continue;
        try found.append(arena, .{ .id = try arena.dupe(u8, id), .folder = try arena.dupe(u8, folder) });
    }
    return found.items;
}

test "a copy is named in the settings until it is forgotten" {
    const testing = std.testing;
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    const first = try note(&settings, arena, "/games/one.partial");
    const second = try note(&settings, arena, "/games/two.partial");
    try testing.expectEqualDeep(@as([]const Leftover, &.{
        .{ .id = first, .folder = "/games/one.partial" },
        .{ .id = second, .folder = "/games/two.partial" },
    }), try all(&settings, arena));
    try forget(&settings, first);
    try testing.expectEqual(1, (try all(&settings, arena)).len);
    try forget(&settings, second);
    try testing.expectEqualStrings("", settings.file.text());
}
