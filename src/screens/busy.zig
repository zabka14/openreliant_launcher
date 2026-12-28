//! What the launcher waits for the end of, on every screen that it holds back: its words, and the button
//! that stops it.

const std = @import("std");

const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const widgets = @import("../ui/widgets.zig");
const installing = @import("installing.zig");
const View = @import("view.zig").View;

/// The button that stops the copy, the deletion, the mod being added, or the look at what the player
/// picked. Returns whether there is one.
pub fn drawCancel(view: *View) bool {
    if (view.launcher.copying) |copying| {
        if (widgets.button(strings.common.cancel, .{ .enabled = !copying.job.isCanceled() })) view.cancel_copy = true;
        return true;
    }
    if (view.launcher.deleting) |deleting| {
        if (widgets.button(strings.common.cancel, .{ .enabled = !deleting.job.isCanceled() })) view.cancel_delete = true;
        return true;
    }
    if (view.launcher.changing_mods) |changing| if (changing.what.canStop()) {
        if (widgets.button(strings.common.cancel, .{ .enabled = !changing.job.isCanceled() })) view.mods = .stop;
        return true;
    };
    if (view.launcher.isCheckLong()) {
        if (widgets.button(strings.common.cancel, .{ .enabled = !view.launcher.checking.?.job.isCanceled() })) view.cancel_check = true;
        return true;
    }
    return false;
}

/// What the launcher waits for the end of, which holds back most of what the player can do. Null when
/// it waits for nothing.
pub fn words(launcher: *const Launcher) ?[]const u8 {
    const game = launcher.game.name;
    if (launcher.gameRuns()) return gui.fill(strings.home.playing, .{ .game = game });
    if (launcher.installLeftRuns()) return gui.fill(strings.home.install_left, .{ .game = game });
    if (launcher.installRuns()) {
        const running = &launcher.installing.?;
        if (running.job.isCanceled()) return strings.home.canceling;
        if (launcher.awaited()) |medium| return gui.fill(strings.drives.insert, .{ .medium = launcher.game.media[medium].name });
        return gui.fill(installing.runningWords(running), .{ .game = game, .folder = running.folder });
    }
    if (launcher.copying) |copying| {
        if (copying.job.isCanceled()) return strings.home.stopping;
        return gui.fill(strings.home.copying, .{ .game = game, .folder = copying.parent });
    }
    if (launcher.deleting) |deleting| {
        return if (deleting.job.isCanceled()) strings.home.canceling else gui.fill(strings.home.deleting, .{ .folder = deleting.folder });
    }
    if (launcher.changing_mods) |changing| {
        if (changing.job.isCanceled()) return strings.home.canceling;
        return switch (changing.what) {
            .adding => |path| gui.fill(strings.mods.adding, .{ .file = std.fs.path.basename(path) }),
            .getting => |name| if (launcher.mods_due.items.len == 0)
                gui.fill(strings.mods.downloading, .{ .name = name })
            else
                gui.fill(strings.mods.downloading_more, .{ .name = name, .count = gui.print("{d}", .{launcher.mods_due.items.len}) }),
            .removing => |name| gui.fill(strings.mods.removing, .{ .name = name }),
        };
    }
    const checking = launcher.checking orelse return null;
    if (!checking.unpacking) return strings.home.checking;
    if (checking.job.isCanceled()) return strings.home.canceling;
    return gui.fill(strings.home.importing, .{ .file = std.fs.path.basename(checking.path) });
}
