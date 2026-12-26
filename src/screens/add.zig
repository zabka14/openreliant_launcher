//! The ways to add an installation. A new one is a field in `Add`: every screen that offers them then
//! has its button, once the compiler has been told its words and what it asks for.

const std = @import("std");

const strings = @import("../core/strings.zig");
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

pub const Add = enum {
    /// Installing the game from its discs.
    discs,
    /// A folder that holds the game already.
    folder,

    fn words(add: Add) []const u8 {
        return switch (add) {
            .discs => strings.install.from_discs,
            .folder => strings.library.add_folder,
        };
    }

    /// Starts adding an installation this way.
    pub fn ask(add: Add, view: *View) void {
        switch (add) {
            .discs => view.go = .install,
            .folder => view.pick = .{
                .what = .game_folder,
                .kind = .folder,
                // Installations are often side by side.
                .start = if (view.launcher.installation()) |shown| std.fs.path.dirname(shown.folder) else null,
            },
        }
    }
};

/// A button for each way.
pub fn buttons(view: *View) void {
    for (std.enums.values(Add)) |add| {
        if (widgets.button(add.words(), .{ .enabled = view.launcher.canPick() })) add.ask(view);
    }
}
