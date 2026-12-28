//! How far a long operation is, as every screen that shows it draws it.

const downloads = @import("../core/download.zig");
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const widgets = @import("../ui/widgets.zig");

/// The download of an engine, in the slot for progress.
pub fn drawDownload(engine: []const u8, getting: Launcher.Getting) void {
    if (getting.job.isCanceled()) return widgets.progress(0, strings.home.canceling);
    switch (getting.step orelse .looking) {
        .looking => widgets.progress(0, if (getting.version) |version|
            gui.fill(strings.home.looking_for, .{ .engine = engine, .version = gui.print("{f}", .{version}) })
        else
            gui.fill(strings.home.looking, .{ .engine = engine })),
        .downloading => |version| {
            const progress = getting.progress orelse downloads.Progress{ .received = 0, .total = 0 };
            const total: f32 = @floatFromInt(@max(1, progress.total));
            widgets.progress(@as(f32, @floatFromInt(progress.received)) / total, gui.fill(strings.home.downloading, .{
                .engine = engine,
                .version = gui.print("{f}", .{version}),
                .done = gui.size(progress.received),
                .total = gui.size(progress.total),
            }));
        },
        .unpacking => |version| widgets.progress(1, gui.fill(strings.home.unpacking, .{ .engine = engine, .version = gui.print("{f}", .{version}) })),
    }
}
