//! The launcher's own settings (`src/core/preferences.zig`), and the way to what the launcher is.

const preferences = @import("../core/preferences.zig");
const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

pub const PreferencesScreen = struct {
    form: form.Form = .{},

    pub fn draw(screen: *PreferencesScreen, view: *View) void {
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(strings.preferences.title);
        }
        {
            page.open(.text);
            defer page.close();
            if (view.launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(strings.preferences.about);
        }
        {
            page.open(.content);
            defer page.close();
            const chosen = view.launcher.preferences();
            var rows: [preferences.list.len]form.Row = undefined;
            for (&rows, preferences.list) |*row, *field| row.* = .{ .field = field, .value = chosen.get(preferences.nameOf(field)) };
            if (screen.form.draw(&rows)) |event| switch (event.what) {
                .changed => |value| view.set_preference = .{ .name = preferences.nameOf(&preferences.list[event.row]), .value = value },
                // None is a path.
                else => {},
            };
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.common.back, .{})) view.go = .home;
            if (widgets.button(strings.about.open, .{})) view.go = .about;
        }
    }
};
