//! The launcher's state and its current screen. It puts the parts together: it gives the screens
//! what the core knows, and does with the platform what they ask for.

const games = @import("games/registry.zig");
const Settings = @import("core/settings.zig").Settings;
const screens = @import("screens/screens.zig");
const Screen = screens.Screen;
const View = @import("screens/view.zig").View;

pub const App = struct {
    settings: *Settings,
    version: []const u8,
    screens: screens.Screens = .{},
    screen: Screen = .home,

    /// Draws the current screen, then does what it asked for.
    pub fn frame(app: *App) void {
        var view: View = .{
            .game = games.all[0],
            .settings = app.settings,
            .version = app.version,
        };
        app.screens.draw(app.screen, &view);
        if (view.go) |screen| app.screen = screen;
    }
};
