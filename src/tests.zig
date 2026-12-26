//! Every file of the launcher, so that `zig build test` compiles them all and runs their tests.
//! `architecture.zig` checks that none is missing. Git joins the lines that two branches add
//! (`.gitattributes`), so their order doesn't matter.

test {
    _ = @import("app.zig");
    _ = @import("architecture.zig");
    _ = @import("cli.zig");
    _ = @import("main.zig");
    _ = @import("core/archive.zig");
    _ = @import("core/crash.zig");
    _ = @import("core/data_folder.zig");
    _ = @import("core/stand_in_archive.zig");
    _ = @import("core/condition.zig");
    _ = @import("core/copy.zig");
    _ = @import("core/crash.zig");
    _ = @import("core/data_folder.zig");
    _ = @import("core/disk.zig");
    _ = @import("core/engines.zig");
    _ = @import("core/field.zig");
    _ = @import("core/game.zig");
    _ = @import("core/game_settings.zig");
    _ = @import("core/download.zig");
    _ = @import("core/fetch.zig");
    _ = @import("core/stand_in_network.zig");
    _ = @import("core/game.zig");
    _ = @import("core/releases.zig");
    _ = @import("core/store.zig");
    _ = @import("core/tar.zig");
    _ = @import("core/held.zig");
    _ = @import("core/ini.zig");
    _ = @import("core/instance.zig");
    _ = @import("core/pace.zig");
    _ = @import("core/job.zig");
    _ = @import("core/settings.zig");
    _ = @import("core/library.zig");
    _ = @import("core/launch.zig");
    _ = @import("core/problem.zig");
    _ = @import("core/launcher.zig");
    _ = @import("core/paths.zig");
    _ = @import("core/process.zig");
    _ = @import("core/profile.zig");
    _ = @import("core/stand_in.zig");
    _ = @import("core/state.zig");
    _ = @import("core/stand_in_program.zig");
    _ = @import("core/strings.zig");
    _ = @import("games/openreliant.zig");
    _ = @import("games/registry.zig");
    _ = @import("games/starlancer.zig");
    _ = @import("platform/dialog.zig");
    _ = @import("platform/open.zig");
    _ = @import("platform/user_folder.zig");
    _ = @import("platform/window.zig");
    _ = @import("screens/add.zig");
    _ = @import("screens/home.zig");
    _ = @import("screens/library.zig");
    _ = @import("screens/screens.zig");
    _ = @import("screens/settings.zig");
    _ = @import("screens/view.zig");
    _ = @import("ui/fonts.zig");
    _ = @import("ui/form.zig");
    _ = @import("ui/gui.zig");
    _ = @import("ui/layout.zig");
    _ = @import("ui/list.zig");
    _ = @import("ui/page.zig");
    _ = @import("ui/theme.zig");
    _ = @import("ui/widgets.zig");
}
