//! Opening something outside the launcher, with the program the player's system has for it. Only
//! what the player clicked for is opened.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const c = @import("c");

/// Opens the web page `address` in the browser. Returns why it couldn't, in the system's words.
pub fn page(arena: Allocator, address: []const u8) Allocator.Error!?[]const u8 {
    // Any other address could start another program.
    std.debug.assert(std.ascii.startsWithIgnoreCase(address, "https://") or std.ascii.startsWithIgnoreCase(address, "http://"));
    return open(arena, address);
}

/// Opens the text file at the full path `path`. Returns why it couldn't, in the system's words.
pub fn file(arena: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
    return open(arena, try fileAddress(arena, builtin.os.tag, path));
}

/// Shows the folder at the full path `path` in the system's file manager. Returns why it couldn't, in
/// the system's words.
pub fn folder(arena: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
    return open(arena, try folderAddress(arena, builtin.os.tag, path));
}

fn folderAddress(arena: Allocator, os: std.Target.Os.Tag, path: []const u8) Allocator.Error![]const u8 {
    const address = try fileAddress(arena, os, path);
    // On Windows, without a separator at the end, it could be taken for a program of the same name
    // beside it, and run it.
    if (os != .windows or std.mem.endsWith(u8, path, "\\") or std.mem.endsWith(u8, path, "/")) return address;
    return std.mem.concat(arena, u8, &.{ address, "\\" });
}

test folderAddress {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try std.testing.expectEqualStrings("C:\\My Games\\one\\", try folderAddress(arena, .windows, "C:\\My Games\\one"));
    try std.testing.expectEqualStrings("C:\\", try folderAddress(arena, .windows, "C:\\"));
    try std.testing.expectEqualStrings("file:///games/one", try folderAddress(arena, .linux, "/games/one"));
}

/// Windows takes the path as it is, and may misread an address with other letters than ASCII's in
/// it. The other systems take an address.
fn fileAddress(arena: Allocator, os: std.Target.Os.Tag, path: []const u8) Allocator.Error![]const u8 {
    if (os == .windows) return path;
    return std.fmt.allocPrint(arena, "file://{f}", .{std.fmt.alt(std.Uri.Component{ .raw = path }, .formatPath)});
}

fn open(arena: Allocator, address: []const u8) Allocator.Error!?[]const u8 {
    if (c.SDL_OpenURL(try arena.dupeSentinel(u8, address, 0))) return null;
    return try arena.dupe(u8, std.mem.span(c.SDL_GetError()));
}

test fileAddress {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try std.testing.expectEqualStrings("file:///home/a%20b/%C3%A9%23.txt", try fileAddress(arena, .linux, "/home/a b/\u{e9}#.txt"));
    try std.testing.expectEqualStrings("C:\\a b\\log.txt", try fileAddress(arena, .windows, "C:\\a b\\log.txt"));
}
