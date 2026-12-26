//! StarLancer, played by OpenReliant.

const Game = @import("../core/game.zig").Game;

pub const game: Game = .{
    .id = "starlancer",
    .name = "StarLancer",
};

/// The words that are this game's alone: its name, and the names of its discs' and folder's files.
/// `src/architecture.zig` checks that they appear nowhere outside this part, in any case.
pub const own_words = [_][]const u8{
    "starlancer",
    "lancer.cab",
    "setupenu.dll",
    "language.dll",
    "itaclang.dll",
    "resource.hog",
    "cd1.hog",
    "cd2.hog",
    "shipstats.bin",
};
