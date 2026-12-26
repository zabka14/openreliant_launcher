//! The launcher's screens. Adding one is a file beside this one, and a line in `Screens`.

const std = @import("std");

const mod_questions = @import("mod_questions.zig");
const pages = @import("../ui/page.zig");
const problem = @import("problem.zig");
const unapplied = @import("unapplied.zig");
const View = @import("view.zig").View;

/// Every screen, with what each keeps from one frame to the next.
pub const Screens = struct {
    home: @import("home.zig").Home = .{},
    versions: @import("versions.zig").Versions = .{},
    install: @import("install.zig").Install = .{},
    options: @import("options.zig").Options = .{},
    complete: @import("complete.zig").Complete = .{},
    installing: @import("installing.zig").Installing = .{},
    settings: @import("settings.zig").Settings = .{},
    library: @import("library.zig").Library = .{},
    mods: @import("mods.zig").Mods = .{},
    catalogue: @import("catalogue.zig").Catalogue = .{},
    repositories: @import("repositories.zig").Repositories = .{},
    preferences: @import("preferences.zig").PreferencesScreen = .{},
    about: @import("about.zig").About = .{},
    starting: @import("starting.zig").StartingScreen = .{},
    launch_options: @import("launch_options.zig").LaunchOptions = .{},
    listing: @import("listing.zig").Listing = .{},

    pub fn draw(screens: *Screens, screen: Screen, view: *View) void {
        const stopped = if (view.launcher.notice) |notice| if (notice.title != null) notice else null else null;
        if (stopped) |notice| {
            pages.shown = "##problem";
            problem.draw(view, notice);
        } else switch (screen) {
            inline else => |which| {
                pages.shown = "##" ++ @tagName(which);
                @field(screens, @tagName(which)).draw(view);
            },
        }
        unapplied.draw(view);
        mod_questions.drawReplace(view);
    }
};

pub const Screen = std.meta.FieldEnum(Screens);

test Screen {
    // `--screen` takes a screen by its name.
    try std.testing.expectEqual(Screen.home, std.meta.stringToEnum(Screen, "home").?);
}
