//! The engine in one discreet line, on the screens where the player waits for it or needs it: how far
//! its download is, or that it is missing, with links to what can be done about it.

const std = @import("std");
const builtin = @import("builtin");

const archives = @import("../core/archive.zig");
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const widgets = @import("../ui/widgets.zig");
const busy = @import("busy.zig");
const home = @import("home.zig");
const progress = @import("progress.zig");
const view_file = @import("view.zig");
const View = view_file.View;

const texts = strings.engine_line;

/// The engine's program, or an archive of it. Programs have an extension on Windows alone.
const filters: []const view_file.Pick.Filter = if (builtin.os.tag == .windows) &.{
    .{ .name = strings.files.programs, .pattern = std.mem.trimStart(u8, builtin.target.exeFileExt(), ".") ++ ";" ++ archives.extensions },
    .{ .name = strings.files.all, .pattern = "*" },
} else &.{};

/// The dialog that takes an engine the player has.
pub fn pick(launcher: *const Launcher) view_file.Pick {
    return .{
        .what = .engine_file,
        .kind = .file,
        .filters = filters,
        // The player has no business in the launcher's own folder.
        .start = if (launcher.engine()) |installed| if (installed.kind == .external) std.fs.path.dirname(installed.program) else null else null,
    };
}

/// Whether the line has something the player should know.
pub fn isNeeded(launcher: *const Launcher) bool {
    if (launcher.getting != null or launcher.isCheckLong()) return true;
    return isMissing(launcher);
}

/// Whether there is no engine to use. One that wasn't looked at yet may be fine.
fn isMissing(launcher: *const Launcher) bool {
    const installed = launcher.engine() orelse return true;
    return installed.answer != null and !installed.isUsable();
}

/// Draws it in the slot for progress.
pub fn draw(view: *View) void {
    const launcher = view.launcher;
    const engine = launcher.game.engine;
    if (launcher.isCheckLong()) {
        const checking = launcher.checking.?;
        widgets.progress(0, busy.words(launcher).?);
        if (widgets.linkAfter(strings.common.cancel, !checking.job.isCanceled())) view.cancel_check = true;
        return;
    }
    if (launcher.getting) |getting| {
        progress.drawDownload(engine.name, getting);
        if (isMissing(launcher)) drawFile(view);
        if (widgets.linkAfter(strings.common.cancel, !getting.job.isCanceled())) view.cancel_download = true;
        return;
    }
    if (isMissing(launcher)) {
        widgets.remarkBeforeLinks(if (launcher.newerSystem()) |system|
            gui.fill(strings.problems.newer_system, .{ .engine = engine.name, .system = system })
        else
            gui.fill(texts.missing, .{ .engine = engine.name }));
        if (widgets.linkAfter(texts.download, launcher.canDownload())) view.download = true;
        drawFile(view);
        return;
    }
    widgets.note(gui.fill(texts.ready, .{ .engine = engine.name, .version = gui.print("{f}", .{launcher.engine().?.version}) }));
}

fn drawFile(view: *View) void {
    if (widgets.linkAfter(texts.use_file, view.launcher.canPick())) view.pick = pick(view.launcher);
}
