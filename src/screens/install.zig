//! The screen that installs from disc images: a field for each medium of the game, which says what
//! the file given there is.

const std = @import("std");

const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const view_file = @import("view.zig");
const View = view_file.View;

pub const Install = struct {
    pub fn draw(_: *Install, view: *View) void {
        const launcher = view.launcher;
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(gui.fill(strings.install.title, .{ .game = launcher.game.name }));
        }
        {
            page.open(.text);
            defer page.close();
            if (launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(strings.install.about);
        }
        {
            page.open(.content);
            defer page.close();
            for (0..launcher.discs.game.media.len) |index| drawField(view, index);
        }
        {
            page.open(.buttons);
            defer page.close();
            // Issue #6 starts the install here, with `launcher.discs.request`.
            if (widgets.button(strings.common.back, .{})) view.go = .home;
        }
    }

    fn drawField(view: *View, index: usize) void {
        const launcher = view.launcher;
        const discs = &launcher.discs;
        const path = discs.pathOf(index);
        const area: widgets.Area = .begin();
        if (widgets.choice(.{
            .label = launcher.discs.game.media[index].name,
            .value = discs.words(gui.frameArena(), index) catch @panic("out of memory"),
            .wrong = discs.isWrong(index),
            .none = strings.install.none,
            .detail = path,
            .button = if (path == null) strings.common.choose else strings.common.change,
        })) view.pick = .{
            .what = .{ .disc = index },
            .kind = .file,
            .filters = filters(launcher.discs.game.images),
            .start = folderFor(view, index),
        };
        switch (discs.status(index)) {
            .found => |found| if (found == .installed) {
                if (widgets.button(strings.library.add_folder, .{ .enabled = launcher.canPick(), .id = index })) {
                    view.add_from_disc = index;
                    view.go = .home;
                }
                widgets.endLine();
            },
            .empty, .looking, .twice => {},
        }
        if (view.drop) |drop| if (area.holds(drop.x, drop.y)) {
            view.drop_disc = index;
        };
    }

    fn filters(images: []const u8) []const view_file.Pick.Filter {
        return gui.frameArena().dupe(view_file.Pick.Filter, &.{
            .{ .name = strings.install.images, .pattern = images },
            .{ .name = strings.files.all, .pattern = "*" },
        }) catch @panic("out of memory");
    }

    /// The images of a game are often side by side: the dialog opens where the last one was.
    fn folderFor(view: *const View, index: usize) ?[]const u8 {
        const discs = &view.launcher.discs;
        if (discs.pathOf(index)) |path| return std.fs.path.dirname(path);
        for (0..view.launcher.discs.game.media.len) |other| {
            if (discs.pathOf(other)) |path| return std.fs.path.dirname(path);
        }
        return null;
    }
};
