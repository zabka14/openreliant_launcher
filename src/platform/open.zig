//! Showing a folder in the system's own file manager.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const Allocator = std.mem.Allocator;

/// Opens the folder at the full path `path`. Returns why it didn't open, in the system's words, or
/// null.
pub fn folder(arena: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
    if (c.SDL_OpenURL(try address(arena, path))) return null;
    return try arena.dupe(u8, std.mem.span(c.SDL_GetError()));
}

/// What SDL is given for the folder at `path`: an address, or on Windows the path itself, whose
/// addresses can't hold every name.
fn address(arena: Allocator, path: []const u8) Allocator.Error![:0]const u8 {
    if (builtin.os.tag == .windows) {
        // With a separator at the end, it can't be taken for a program of the same name beside it.
        const separator = if (std.mem.endsWith(u8, path, "\\") or std.mem.endsWith(u8, path, "/")) "" else "\\";
        return std.mem.concatWithSentinel(arena, u8, &.{ path, separator }, 0);
    }
    var written: std.Io.Writer.Allocating = .init(arena);
    written.writer.writeAll("file://") catch return error.OutOfMemory;
    std.Uri.Component.percentEncode(&written.writer, path, isPlain) catch return error.OutOfMemory;
    return written.toOwnedSliceSentinel(0);
}

fn isPlain(character: u8) bool {
    return switch (character) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '.', '_', '~', '/' => true,
        else => false,
    };
}

test address {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    if (builtin.os.tag == .windows) {
        try std.testing.expectEqualStrings("C:\\My Games\\one\\", try address(arena, "C:\\My Games\\one"));
        try std.testing.expectEqualStrings("C:\\", try address(arena, "C:\\"));
    } else {
        try std.testing.expectEqualStrings("file:///my%20games/one%23%C3%A9", try address(arena, "/my games/one#\u{e9}"));
    }
}
