//! What the launcher asks of a game. The rest of the launcher knows this contract alone, and never
//! names a game, its discs or its files: `src/games/` holds one description for each game, and the
//! list of games.
//!
//! The contract is written as a protocol: plain values one way, events the other (`job.zig`), so
//! that a description can drive another program, read files, or be a stand-in for the tests. It
//! grows with what the launcher does: each part of it (the media, the options, the engine, looking
//! at a path, installing, the arguments to play with, and the mods, settings and look that a game
//! may not have) comes with the first screen that needs it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const Engine = @import("engines.zig").Engine;
const Mods = @import("mods.zig").Description;
const SettingsFile = @import("game_settings.zig").Description;

pub const Game = struct {
    /// What the launcher's settings call the game. It never changes, and is made of small letters,
    /// digits and hyphens, so that it can also name a section or a folder.
    id: []const u8,
    /// The game's name, as the player reads it.
    name: []const u8,
    /// The program that plays the game. Several games may share one.
    engine: *const Engine,
    /// Looks at the folder `path` for the installed game, without changing anything in it. The names
    /// it returns are in `arena`.
    inspect: *const fn (arena: Allocator, io: Io, path: []const u8) InspectError!Inspection,
    /// What the engine is given to play the game installed in `folder`.
    arguments: *const fn (arena: Allocator, folder: []const u8) Allocator.Error![]const []const u8,
    /// The game's settings the player can change here, for a game that keeps them in a file the
    /// launcher can write.
    settings: ?SettingsFile = null,
    /// How the game keeps its mods, for a game that has some. The file of its settings then says
    /// which are on, so it needs `settings` too.
    mods: ?*const Mods = null,
};

pub const InspectError = Allocator.Error || Io.Cancelable;

/// What a folder holds.
pub const Inspection = union(enum) {
    /// The game is installed in this folder: the one looked at, or one inside it.
    installed: []const u8,
    /// The first of the game's files that the folder lacks.
    missing: []const u8,
    /// There is no such folder.
    no_folder,
    unreadable: anyerror,
};

/// Whether `id` can be a game's `id`.
pub fn isId(id: []const u8) bool {
    if (id.len == 0) return false;
    for (id) |character| switch (character) {
        'a'...'z', '0'...'9', '-' => {},
        else => return false,
    };
    return true;
}

test isId {
    try std.testing.expect(isId("test-game-2"));
    try std.testing.expect(!isId(""));
    try std.testing.expect(!isId("Test Game"));
}
