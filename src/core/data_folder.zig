//! The folder the launcher keeps its own files in: the one the system gives each user, or the one
//! `--data-dir` names. Never the folder of its program, which may not be writable.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What the folder holds. Each is made by the part of the launcher that first needs it.
pub const Entry = enum {
    /// The launcher's settings, and the list of installations.
    settings,
    /// The launcher's own log.
    log,
    /// Held by the launcher while it runs, so that only one does (`instance.zig`).
    lock,
    /// Made by another start of the launcher, to ask the one that runs for its window.
    call,
    /// Held by the game while it runs (`launch.zig`).
    running,
    /// The engines, one folder for each version.
    engines,
    /// Downloads that aren't whole yet.
    downloads,
    /// What can be fetched or read again: catalogues, thumbnails, a disc's pictures.
    cache,
    /// The logs of installs, and those kept after a crash.
    logs,
    /// The games installed where the launcher proposes.
    games,

    pub fn name(entry: Entry) []const u8 {
        return switch (entry) {
            .settings => "launcher.ini",
            .log => "launcher.log",
            .lock => "launcher.lock",
            .call => "launcher.call",
            .running => "game.running",
            .engines, .downloads, .cache, .logs, .games => @tagName(entry),
        };
    }
};

pub const DataFolder = struct {
    path: []const u8,

    /// Where `entry` is.
    pub fn join(folder: DataFolder, arena: Allocator, entry: Entry) Allocator.Error![]const u8 {
        return std.fs.path.join(arena, &.{ folder.path, entry.name() });
    }
};

test DataFolder {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const sep = std.fs.path.sep_str;
    // The system's folder ends with a separator, the one a person gives may not.
    for ([_][]const u8{ "data", "data" ++ sep }) |path| {
        const folder: DataFolder = .{ .path = path };
        try std.testing.expectEqualStrings("data" ++ sep ++ "launcher.ini", try folder.join(arena.allocator(), .settings));
        try std.testing.expectEqualStrings("data" ++ sep ++ "engines", try folder.join(arena.allocator(), .engines));
    }
}
