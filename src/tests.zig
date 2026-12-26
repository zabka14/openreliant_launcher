//! Every file of the launcher, so that `zig build test` compiles them all and runs their tests.
//! `architecture.zig` checks that none is missing. Git joins the lines that two branches add
//! (`.gitattributes`), so their order doesn't matter.

test {
    _ = @import("app.zig");
    _ = @import("architecture.zig");
    _ = @import("cli.zig");
    _ = @import("main.zig");
    _ = @import("core/data_folder.zig");
    _ = @import("core/game.zig");
    _ = @import("core/ini.zig");
    _ = @import("core/job.zig");
    _ = @import("core/settings.zig");
    _ = @import("core/stand_in.zig");
    _ = @import("core/strings.zig");
    _ = @import("games/registry.zig");
    _ = @import("games/starlancer.zig");
    _ = @import("platform/user_folder.zig");
    _ = @import("platform/window.zig");
    _ = @import("screens/home.zig");
    _ = @import("screens/screens.zig");
    _ = @import("screens/view.zig");
    _ = @import("ui/fonts.zig");
    _ = @import("ui/gui.zig");
    _ = @import("ui/layout.zig");
    _ = @import("ui/page.zig");
    _ = @import("ui/theme.zig");
    _ = @import("ui/widgets.zig");
}
