//! The screen that installs from disc images: a field for each medium of the game, which says what
//! the file given there is, and the folder to install in.

const std = @import("std");

const driveWords = @import("../core/discs.zig").driveWords;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const home = @import("home.zig");
const view_file = @import("view.zig");
const View = view_file.View;

pub const Install = struct {
    pub fn draw(_: *Install, view: *View) void {
        const launcher = view.launcher;
        // The folder was made ready, and the installer started.
        if (launcher.installRuns()) view.go = .installing;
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
            if (launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(home.busy(launcher) orelse
                if (launcher.getting != null) strings.install.getting else strings.install.about);
        }
        {
            page.open(.content);
            defer page.close();
            for (0..launcher.discs.game.media.len) |index| drawField(view, index);
            drawDrives(view);
            drawDestination(view);
        }
        {
            page.open(.buttons);
            defer page.close();
            const ready = launcher.canInstall() catch @panic("out of memory");
            if (widgets.button(strings.install.start, .{ .kind = .main, .enabled = ready })) view.install = true;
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
            .none = if (discs.isAskedLater(index)) gui.fill(strings.drives.later, .{ .medium = discs.game.media[0].name }) else strings.install.none,
            .detail = if (discs.isInDrive(index)) gui.fill(strings.drives.drive, .{ .drive = path.? }) else path,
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
        if (discs.isWrong(index)) {
            if (widgets.button(strings.drives.clear, .{ .id = index })) view.clear_disc = index;
            widgets.endLine();
        }
        if (view.drop) |drop| if (area.holds(drop.x, drop.y)) {
            view.drop_disc = index;
        };
    }

    /// The discs in the drives that no field holds.
    fn drawDrives(view: *View) void {
        const launcher = view.launcher;
        const discs = &launcher.discs;
        for (launcher.drives.found orelse return, 0..) |drive, index| {
            const taken = for (0..discs.game.media.len) |field| {
                if (discs.isInDrive(field) and std.mem.eql(u8, discs.pathOf(field).?, drive.path)) break true;
            } else false;
            if (taken) continue;
            const words = driveWords(gui.frameArena(), discs.game, drive) catch @panic("out of memory");
            const place = gui.fill(strings.drives.drive, .{ .drive = drive.path });
            if (widgets.choice(.{
                .label = place,
                .value = words,
                .wrong = drive.found == .unreadable,
                .none = strings.install.none,
                .button = strings.drives.use,
                .enabled = drive.found == .medium,
            })) view.take_drive = index;
        }
    }

    /// The folder to install in, and what is wrong with it.
    fn drawDestination(view: *View) void {
        const launcher = view.launcher;
        const texts = strings.install;
        const destination = launcher.destination;
        const game = launcher.game.name;
        const words: ?[]const u8 = if (destination) |place| switch (place.found) {
            .free => null,
            .unfinished => gui.fill(texts.unfinished, .{ .game = game }),
            .filled => gui.fill(texts.filled, .{ .game = game }),
            .game => gui.fill(texts.holds_game, .{ .game = game }),
            .unwritable => |err| gui.fill(texts.unwritable, .{ .reason = strings.reason(err) }),
            .no_room => |room| gui.fill(texts.no_room, .{ .game = game, .needed = gui.size(room.needed), .free = gui.size(room.free) }),
        } else null;
        const path = if (destination) |place| place.path else null;
        if (widgets.choice(.{
            .label = texts.destination,
            .value = words orelse path,
            .wrong = if (destination) |place| place.found != .free and place.found != .unfinished else false,
            .none = texts.none,
            .detail = if (words != null) path else null,
            .button = if (path == null) strings.common.choose else strings.common.change,
            .enabled = launcher.canPick(),
        })) view.pick = .{ .what = .install_folder, .kind = .folder };
        if (destination) |place| if (place.found == .game) {
            if (widgets.button(strings.library.add_folder, .{ .enabled = launcher.canPick() })) {
                view.add_from_destination = true;
                view.go = .home;
            }
            widgets.endLine();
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
