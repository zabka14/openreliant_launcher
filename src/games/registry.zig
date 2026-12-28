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

test "each setting of a game has an id of its own, and makes sense" {
    for (all) |game| if (game.settings) |described| for (described.settings, 0..) |setting, index| {
        try std.testing.expect(setting.isValid());
        // What it needs, and the keys that wake it, are there.
        for (setting.needs) |need| try std.testing.expect(for (described.settings) |other| {
            if (std.mem.eql(u8, other.field.id, need.id)) break std.meta.activeTag(need.not) == other.field.kind;
        } else false);
        for (setting.original_until) |key| try std.testing.expect(for (described.settings) |other| {
            if (std.mem.eql(u8, other.key, key) and std.mem.eql(u8, other.section, setting.section)) break true;
        } else false);
        for (described.settings[0..index]) |before| try std.testing.expect(!std.mem.eql(u8, before.field.id, setting.field.id));
    };
}

test "each launch option of a game has an id of its own, makes sense, and stands with those that last as long" {
    for (all) |game| for (game.launch_options, 0..) |option, index| {
        try std.testing.expect(option.isValid() and contract.isId(option.field.id));
        for (game.launch_options[0..index]) |before| try std.testing.expect(!std.mem.eql(u8, before.field.id, option.field.id));
        if (index > 0 and game.launch_options[index - 1].lasts != option.lasts) try std.testing.expect(option.lasts == .start);
    };
}

test "each option of an install has an id of its own, makes sense, and is off by default" {
    for (all) |game| for (game.options, 0..) |option, index| {
        try std.testing.expect(option.isValid());
        for (game.options[0..index]) |before| {
            try std.testing.expect(!std.mem.eql(u8, before.field.id, option.field.id));
            try std.testing.expect(!std.meta.eql(before.what, option.what));
        }
        if (option.what == .without) try std.testing.expect(option.what.without < game.media.len);
    };
}

test "each game has an id of its own" {
    for (all) |game| {
        try std.testing.expect(contract.isId(game.id));
        try std.testing.expectEqual(game, find(game.id).?);
    }
    try std.testing.expectEqual(null, find("no-such-game"));
}
