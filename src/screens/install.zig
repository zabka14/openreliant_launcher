//! The screen that installs from disc images: a field for each medium of the game, which says what
//! the file given there is, and the folder to install in.

const std = @import("std");

const driveWords = @import("../core/discs.zig").driveWords;
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Slots = @import("../ui/layout.zig").Slots;
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const engine_line = @import("engine_line.zig");
const busy = @import("busy.zig");
const home = @import("home.zig");
const pin = @import("pin.zig");
const view_file = @import("view.zig");
const View = view_file.View;

pub const Install = struct {
    /// What the player said they have.
    source: view_file.Source = .any,

    pub fn draw(screen: *Install, view: *View) void {
        const launcher = view.launcher;
        // The folder was made ready, and the installer started.
        if (launcher.installRuns()) view.go = .installing;
        var slots: Slots = .initMany(&.{ .title, .text, .content, .buttons });
        const engine_waits = engine_line.isNeeded(launcher);
        if (engine_waits) slots.insert(.progress);
        const page: Page = .begin(slots);
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(gui.fill(strings.install.title, .{ .game = launcher.game.name }));
        }
        {
            page.open(.text);
            defer page.close();
            if (launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(screen.situation(launcher));
        }
        {
            page.open(.content);
            defer page.close();
            for (0..launcher.discs.game.media.len) |index| if (launcher.discs.needs(index)) drawField(view, index);
            drawDrives(view);
            drawDestination(view);
            if (launcher.discs.options.list.len > 0 or pin.row(launcher, .next_install, "") != null) drawOptions(view);
        }
        if (engine_waits) {
            page.open(.progress);
            defer page.close();
            engine_line.draw(view);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (launcher.install_waits) {
                if (widgets.button(strings.common.cancel, .{ .kind = .main })) view.stop_waiting = true;
            } else {
                const start = launcher.installStart() catch @panic("out of memory");
                if (widgets.button(strings.install.start, .{ .kind = .main, .enabled = start != .never })) view.install = true;
            }
            if (widgets.button(strings.common.back, .{})) view.go = .home;
        }
    }

    fn situation(screen: *const Install, launcher: *const Launcher) []const u8 {
        const texts = strings.install;
        if (launcher.install_waits) {
            const engine = launcher.game.engine;
            return if (engine_line.isNeeded(launcher)) gui.fill(texts.waits, .{ .engine = engine.name }) else texts.starts_soon;
        }
        // The engine's line tells a long check already.
        const waiting = if (launcher.isCheckLong()) null else busy.words(launcher);
        if (launcher.resuming != null) return texts.resuming;
        if (waiting) |words| return words;
        if (launcher.destination) |place| if (place.found == .unfinished) return texts.discs_needed;
        return switch (screen.source) {
            .any => texts.about,
            .images => texts.about_images,
            .drive => texts.about_drive,
        };
    }

    fn drawField(view: *View, index: usize) void {
        const launcher = view.launcher;
        const discs = &launcher.discs;
        const path = discs.pathOf(index);
        const area: widgets.Area = .begin();
        const folders = discs.options.has(.folders);
        const pressed = widgets.choices(.{
            .label = launcher.discs.game.media[index].name,
            .value = discs.words(gui.frameArena(), index) catch @panic("out of memory"),
            .wrong = discs.isWrong(index),
            .none = if (discs.isAskedLater(index)) gui.fill(strings.drives.later, .{ .medium = discs.game.media[0].name }) else strings.install.none,
            .detail = if (discs.isInDrive(index)) gui.fill(strings.drives.drive, .{ .drive = path.? }) else path,
            .button = if (folders) strings.common.file else if (path == null) strings.common.choose else strings.common.change,
            .more = if (folders) &.{strings.common.folder} else &.{},
        });
        if (pressed) |button| view.pick = .{
            .what = .{ .disc = index },
            .kind = if (button == 0) .file else .folder,
            .filters = if (button == 0) filters(launcher.discs.game.images) else &.{},
            .start = folderFor(view, index),
        };
        if (discs.isUnknown(index)) {
            const engine = launcher.game.engine;
            if (widgets.link(gui.fill(strings.install.report_release, .{ .engine = engine.name }), .{ .width = gui.px(320) })) {
                view.open = .{ .page = engine.issues };
            }
        }
        switch (discs.status(index)) {
            .found => |found| if (found == .installed) {
                if (widgets.button(strings.library.add_folder, .{ .enabled = launcher.canPick(), .id = index })) {
                    view.add_from_disc = index;
                    view.go = .home;
                }
                widgets.endLine();
            },
            .empty, .looking, .twice, .unneeded => {},
        }
        if (discs.isWrong(index)) {
            if (widgets.button(strings.common.clear, .{ .id = index })) view.clear_disc = index;
            widgets.endLine();
        }
        if (view.drop) |drop| if (area.holds(drop.x, drop.y)) {
            view.drop_disc = index;
        };
    }

    /// The way to the options, and the ones that ask for something.
    fn drawOptions(view: *View) void {
        const options = &view.launcher.discs.options;
        if (widgets.link(strings.install.options, .{ .width = gui.px(320) })) view.go = .options;
        var labels: std.ArrayList([]const u8) = .empty;
        for (options.list, 0..) |option, index| if (options.isOn(index)) {
            labels.append(gui.frameArena(), option.field.label) catch @panic("out of memory");
        };
        if (view.launcher.install_version) |version| {
            labels.append(gui.frameArena(), gui.fill(strings.pin.stay, .{ .version = gui.print("{f}", .{version}) })) catch @panic("out of memory");
        }
        if (labels.items.len == 0) return;
        const all = std.mem.join(gui.frameArena(), ", ", labels.items) catch @panic("out of memory");
        widgets.beside();
        widgets.text(gui.fill(strings.install.options_set, .{ .options = all }));
    }

    /// The discs in the drives that no field holds, and that the install can use.
    fn drawDrives(view: *View) void {
        const launcher = view.launcher;
        const discs = &launcher.discs;
        for (launcher.drives.found orelse return, 0..) |drive, index| {
            const taken = for (0..discs.game.media.len) |field| {
                if (discs.isInDrive(field) and std.mem.eql(u8, discs.pathOf(field).?, drive.path)) break true;
            } else false;
            if (taken) continue;
            if (drive.found == .medium and !discs.needs(drive.found.medium.medium)) continue;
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
            .reserved => texts.reserved,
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
