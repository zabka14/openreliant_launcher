//! The launcher's window: its current screen, and what the screens ask for. It puts the parts
//! together: it gives the screens what the core knows, and does with the core and the platform what
//! they ask for.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Launcher = @import("core/launcher.zig").Launcher;
const dialogs = @import("platform/dialog.zig");
const open = @import("platform/open.zig");
const Window = @import("platform/window.zig").Window;
const screens = @import("screens/screens.zig");
const Screen = screens.Screen;
const views = @import("screens/view.zig");
const gui = @import("ui/gui.zig");

pub const App = struct {
    launcher: *Launcher,
    window: *const Window,
    version: []const u8,
    dialog: dialogs.Dialog,
    /// What the open dialog is for.
    picking: views.Pick.What = .game_folder,
    screens: screens.Screens = .{},
    screen: Screen = .home,

    /// Takes in what happened since the last frame, even when there is no frame to draw.
    pub fn update(app: *App) Allocator.Error!void {
        if (app.dialog.take()) |result| switch (result) {
            .chosen => |path| try app.picked(path),
            .canceled => {},
            .failed => |why| try app.launcher.report(.{ .no_dialog = why }),
        };
        try app.launcher.update();
    }

    /// Does what the last dialog was for with `path`, which the player chose.
    fn picked(app: *App, path: []const u8) Allocator.Error!void {
        switch (app.picking) {
            .game_folder => try app.launcher.pickFolder(path),
            .engine_program => try app.launcher.pickEngine(path),
            .moved_folder => try app.launcher.locate(path),
            .copy_folder => try app.launcher.copyTo(path),
        }
    }

    /// Draws the current screen, then does what it asked for.
    pub fn frame(app: *App) Allocator.Error!void {
        var view: views.View = .{ .launcher = app.launcher, .version = app.version };
        app.screens.draw(app.screen, &view);
        if (view.go) |screen| app.screen = screen;
        if (view.play) try app.launcher.play();
        if (view.pick) |pick| try app.openDialog(pick);
        if (view.cancel_copy) app.launcher.cancelCopy();
        if (app.launcher.installation()) |installation| {
            if (view.open_folder) if (try open.folder(gui.frameArena(), installation.folder)) |why| {
                try app.launcher.report(.{ .folder_not_opened = .{ .folder = installation.folder, .reason = why } });
            };
            if (view.remove) try app.launcher.remove(installation.id);
        }
    }

    fn openDialog(app: *App, pick: views.Pick) Allocator.Error!void {
        // The one that is open keeps its purpose.
        if (app.dialog.isOpen()) return;
        const filters = try gui.frameArena().alloc(dialogs.Filter, pick.filters.len);
        for (filters, pick.filters) |*filter, given| filter.* = .{ .name = given.name, .pattern = given.pattern };
        app.picking = pick.what;
        try app.dialog.show(app.window.handle, .{
            .kind = switch (pick.kind) {
                .folder => .folder,
                .file => .file,
            },
            .filters = filters,
            .start = pick.start,
        });
    }
};
