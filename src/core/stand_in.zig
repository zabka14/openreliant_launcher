//! A game that doesn't exist, for the tests of what works on any game.

const Game = @import("game.zig").Game;

pub const game: Game = .{ .id = "stand-in", .name = "Stand-in Game" };

test game {
    const std = @import("std");
    try std.testing.expect(@import("game.zig").isId(game.id));
}
