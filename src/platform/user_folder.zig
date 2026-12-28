//! The folder the system gives each user for a program's own files.

const std = @import("std");
const c = @import("c");

/// The user's own folders: their home, and what the system calls their documents, their desktop and so
/// on, which may be elsewhere.
pub fn places(arena: std.mem.Allocator) std.mem.Allocator.Error![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (0..c.SDL_FOLDER_COUNT) |folder| {
        // Those the system doesn't have are null.
        const path = c.SDL_GetUserFolder(@intCast(folder)) orelse continue;
        try found.append(arena, try arena.dupe(u8, std.mem.span(path)));
    }
    return found.items;
}

test places {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const found = try places(memory.allocator());
    try std.testing.expect(found.len > 0);
    for (found) |path| try std.testing.expect(std.fs.path.isAbsolute(path));
}

/// The user's desktop folder, where the launcher puts its shortcut. Null when the system gives none.
pub fn desktop(arena: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
    const folder = c.SDL_GetUserFolder(c.SDL_FOLDER_DESKTOP) orelse return null;
    // SDL ends it with a separator.
    return try arena.dupe(u8, std.mem.trimEnd(u8, std.mem.span(folder), "/\\"));
}

/// The folder that games go in by default: `Games` in the user's home, as other launchers have it, on
/// every system. It needs no administrator's rights, and the game can write in it. Null when the system
/// gives no home.
pub fn games(arena: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
    const home = c.SDL_GetUserFolder(c.SDL_FOLDER_HOME) orelse return null;
    return try std.fs.path.join(arena, &.{ std.mem.span(home), "Games" });
}

test games {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const folder = try games(memory.allocator()) orelse return;
    try std.testing.expect(std.fs.path.isAbsolute(folder));
    try std.testing.expectEqualStrings("Games", std.fs.path.basename(folder));
}

/// The launcher's folder for this user, made if it isn't there: `%APPDATA%\OpenReliant\Launcher` on
/// Windows, `~/Library/Application Support/OpenReliant/Launcher` on macOS, and
/// `~/.local/share/OpenReliant/Launcher` on Linux. Null when the system gives none.
pub fn find(arena: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
    const path = c.SDL_GetPrefPath("OpenReliant", "Launcher") orelse return null;
    defer c.SDL_free(path);
    return try arena.dupe(u8, std.mem.span(path));
}
