//! What a screen is given to draw a frame, and how it asks for something. A screen knows the core
//! and the interface alone: what it shows comes from here, and what it can't do itself, such as
//! opening another screen, it asks for here, and the program does it (`src/app.zig`).

const Game = @import("../core/game.zig").Game;
const Settings = @import("../core/settings.zig").Settings;
const Screen = @import("screens.zig").Screen;

pub const View = struct {
    /// The game the launcher shows.
    game: *const Game,
    settings: *Settings,
    /// The launcher's own version.
    version: []const u8,
    /// Set by a screen to open another once the frame is drawn.
    go: ?Screen = null,
};
