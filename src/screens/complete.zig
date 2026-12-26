//! The screen that adds something to the installation shown: a disc that its install left out, a
//! translation, or the game's own text again.

const std = @import("std");

const completions = @import("../core/completion.zig");
const Completion = completions.Completion;
const text_field = completions.text_field;
const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const busy = @import("busy.zig");
const home = @import("home.zig");
const View = @import("view.zig").View;

const texts = strings.complete;

pub const Complete = struct {
    form: form.Form = .{},

    pub fn draw(screen: *Complete, view: *View) void {
        const launcher = view.launcher;
        if (launcher.installRuns()) view.go = .installing;
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(gui.fill(texts.title, .{ .game = launcher.game.name }));
        }
        {
            page.open(.text);
            defer page.close();
            if (launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(busy.words(launcher) orelse
                if (launcher.getting != null) strings.complete.getting else texts.about);
        }
        // The installation may have changed under the screen, such as when its folder went away.
        const allowed = launcher.allowsCompletion();
        if (allowed) {
            page.open(.content);
            defer page.close();
            screen.drawText(view);
            widgets.heading(texts.discs);
            for (0..launcher.game.media.len) |index| if (launcher.completion.discs.needs(index)) drawDisc(view, index);
        }
        {
            page.open(.buttons);
            defer page.close();
            const ready = launcher.canComplete() catch @panic("out of memory");
            if (widgets.button(texts.start, .{ .kind = .main, .enabled = ready })) view.complete = true;
            if (widgets.button(strings.common.back, .{})) view.go = .home;
        }
    }

    fn drawText(screen: *Complete, view: *View) void {
        const completion = &view.launcher.completion;
        const game = view.launcher.game;
        const option = completion.translationOption() orelse return;
        const remarks: []const form.Remark = &.{.{
            .words = gui.fill(texts.from_disc, .{ .medium = game.media[game.completion.?.text_medium].name }),
        }};
        const translation = completion.discs.options.translation() orelse "";
        // Its group is the one of the choice above it.
        var path_field = option.field;
        path_field.group = text_field.group;
        const rows = [_]form.Row{
            .{ .field = &text_field, .value = .{ .choice = @tagName(completion.text) }, .remarks = if (completion.text == .original) remarks else &.{} },
            .{ .field = &path_field, .value = .{ .path = translation } },
        };
        const event = screen.form.draw(rows[0..if (completion.text == .translation) 2 else 1]) orelse return;
        switch (event.what) {
            .changed => |value| switch (value) {
                .choice => |name| view.set_text = std.meta.stringToEnum(Completion.Text, name),
                .path => view.clear_translation = true,
                .toggle, .range, .text => unreachable,
            },
            .pick => |kind| view.pick = .{ .what = .added_translation, .kind = switch (kind) {
                .folder => .folder,
                .file => .file,
            } },
            // No row offers it.
            .reset => unreachable,
        }
    }

    fn drawDisc(view: *View, index: usize) void {
        const launcher = view.launcher;
        const discs = &launcher.completion.discs;
        const missing = if (launcher.installation()) |installed| installed.missing.isSet(index) else false;
        const wanted = launcher.completion.text == .original and index == launcher.game.completion.?.text_medium;
        const path = discs.pathOf(index);
        const area: widgets.Area = .begin();
        if (widgets.choices(.{
            .label = launcher.game.media[index].name,
            .value = discs.words(gui.frameArena(), index) catch @panic("out of memory"),
            .wrong = discs.isWrong(index),
            .none = if (wanted) texts.needed else if (missing) texts.missing else texts.installed,
            .detail = if (discs.isInDrive(index)) gui.fill(strings.drives.drive, .{ .drive = path.? }) else path,
            .button = strings.common.file,
            .more = &.{strings.common.folder},
        })) |button| view.pick = .{
            .what = .{ .added_disc = index },
            .kind = if (button == 0) .file else .folder,
            .filters = if (button == 0) gui.frameArena().dupe(@import("view.zig").Pick.Filter, &.{
                .{ .name = strings.install.images, .pattern = launcher.game.images },
                .{ .name = strings.files.all, .pattern = "*" },
            }) catch @panic("out of memory") else &.{},
            .start = if (path) |given| std.fs.path.dirname(given) else null,
        };
        if (view.drop) |drop| if (area.holds(drop.x, drop.y)) {
            view.drop_added = index;
        };
    }
};
