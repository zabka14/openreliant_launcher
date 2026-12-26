//! The games the launcher knows. Adding one is a file beside this one, and a line in `modules`.

const std = @import("std");
const contract = @import("../core/game.zig");
const Game = contract.Game;

const modules = .{
    @import("starlancer.zig"),
};

pub const all: [modules.len]*const Game = blk: {
    var games: [modules.len]*const Game = undefined;
    for (&games, 0..) |*game, index| game.* = &modules[index].game;
    break :blk games;
};

/// The words that belong to one game, which only its description may use.
pub const own_words: []const []const u8 = blk: {
    var words: []const []const u8 = &.{};
    for (0..modules.len) |index| words = words ++ modules[index].own_words;
    break :blk words;
};

/// The game the settings call `id`.
pub fn find(id: []const u8) ?*const Game {
    for (all) |game| if (std.mem.eql(u8, game.id, id)) return game;
    return null;
}

test "each game has an id of its own" {
    for (all) |game| {
        try std.testing.expect(contract.isId(game.id));
        try std.testing.expectEqual(game, find(game.id).?);
    }
    try std.testing.expectEqual(null, find("no-such-game"));
}
