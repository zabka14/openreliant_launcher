//! The options of the next install, as the game's description lists them, and the version of the engine.

const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const pin = @import("pin.zig");
const View = @import("view.zig").View;

pub const Options = struct {
    form: form.Form = .{},

    pub fn draw(screen: *Options, view: *View) void {
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(strings.options.title);
        }
        {
            page.open(.text);
            defer page.close();
            widgets.text(gui.fill(strings.options.about, .{ .game = view.launcher.game.name }));
        }
        {
            page.open(.content);
            defer page.close();
            screen.drawOptions(view);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.common.back, .{})) view.go = .install;
        }
    }

    fn drawOptions(screen: *Options, view: *View) void {
        const options = &view.launcher.discs.options;
        const all = gui.frameArena().alloc(form.Row, options.list.len + 1) catch @panic("out of memory");
        const version = pin.row(view.launcher, .next_install, view.launcher.game.engine.name);
        if (version) |row| all[options.list.len] = row;
        const rows = all[0 .. options.list.len + @intFromBool(version != null)];
        for (rows[0..options.list.len], options.list, options.values) |*row, *option, value| row.* = .{ .field = &option.field, .value = value };
        const event = screen.form.draw(rows) orelse return;
        if (event.row == options.list.len) {
            view.install_with = pin.chosen(event.what.changed.choice);
            return;
        }
        switch (event.what) {
            .changed => |value| view.set_option = .{ .index = event.row, .value = value },
            .pick => |kind| view.pick = .{
                .what = .{ .install_option = event.row },
                .kind = switch (kind) {
                    .folder => .folder,
                    .file => .file,
                },
            },
            // No row offers it: a switch is put back by itself, and a path has its own button.
            .reset => unreachable,
        }
    }
};
