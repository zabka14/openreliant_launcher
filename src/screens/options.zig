//! The options of the next install, as the game's description lists them.

const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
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
        const rows = gui.frameArena().alloc(form.Row, options.list.len) catch @panic("out of memory");
        for (rows, options.list, options.values) |*row, *option, value| row.* = .{ .field = &option.field, .value = value };
        const event = screen.form.draw(rows) orelse return;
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
