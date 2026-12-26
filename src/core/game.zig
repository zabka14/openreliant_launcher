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

pub const Game = struct {
    /// What the launcher's settings call the game. It never changes, and is made of small letters,
    /// digits and hyphens, so that it can also name a section or a folder.
    id: []const u8,
    /// The game's name, as the player reads it.
    name: []const u8,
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
