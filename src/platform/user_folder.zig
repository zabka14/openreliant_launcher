//! The folder the system gives each user for a program's own files.

const std = @import("std");
const c = @import("c");

/// The launcher's folder for this user, made if it isn't there: `%APPDATA%\OpenReliant\Launcher` on
/// Windows, `~/Library/Application Support/OpenReliant/Launcher` on macOS, and
/// `~/.local/share/OpenReliant/Launcher` on Linux. Null when the system gives none.
pub fn find(arena: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
    const path = c.SDL_GetPrefPath("OpenReliant", "Launcher") orelse return null;
    defer c.SDL_free(path);
    return try arena.dupe(u8, std.mem.span(path));
}
