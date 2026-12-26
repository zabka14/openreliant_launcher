//! The launch options that the game starts with, in a few words, for each screen it starts from.

const std = @import("std");

const launch_options = @import("../core/launch_options.zig");
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const widgets = @import("../ui/widgets.zig");

/// The options of the installation shown.
pub fn draw(launcher: *const Launcher) void {
    const installation = launcher.installation() orelse return;
    for ([_]struct { launch_options.Lasts, []const u8 }{
        .{ .installation, strings.launch_options.every_start_with },
        .{ .start, strings.launch_options.next_start_with },
    }) |line| {
        const lasts, const words = line;
        const chosen = launch_options.summary(gui.frameArena(), installation.options, lasts) catch @panic("out of memory");
        if (chosen) |list| widgets.wrappedNote(gui.fill(words, .{ .options = list }));
    }
}

/// What the player should know of the mods that the options name and that aren't there, or null.
pub fn missingMods(launcher: *const Launcher) ?[]const u8 {
    const names = launcher.missingMods(gui.frameArena()) catch @panic("out of memory");
    if (names.len == 0) return null;
    return gui.fill(strings.launch_options.missing_mods, .{
        .engine = launcher.game.engine.name,
        .folder = launcher.game.mods.?.folder,
        .names = std.mem.join(gui.frameArena(), strings.launch_options.between, names) catch @panic("out of memory"),
    });
}
