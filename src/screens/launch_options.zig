//! What the installation shown is started with, as the options its game's description lists: first
//! those that are kept, then those for the next start alone.

const std = @import("std");

const Option = @import("../core/launch_options.zig").Option;
const valueOf = @import("../core/launch_options.zig").valueOf;
const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const chosen_options = @import("chosen_options.zig");
const View = @import("view.zig").View;

pub const LaunchOptions = struct {
    form: form.Form = .{},
    /// What the player typed last and the game refuses, until they change it or leave.
    refused: ?Refused = null,

    const Refused = struct {
        option: *const Option,
        buffer: [form.max_text]u8,
        len: usize,

        fn text(refused: *const Refused) []const u8 {
            return refused.buffer[0..refused.len];
        }
    };

    pub fn draw(screen: *LaunchOptions, view: *View) void {
        const launcher = view.launcher;
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(strings.launch_options.title);
        }
        {
            page.open(.text);
            defer page.close();
            screen.drawState(view);
        }
        {
            page.open(.content);
            defer page.close();
            screen.drawOptions(view);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.common.back, .{})) view.go = .home;
            for (launcher.game.listings, 0..) |*listing, index| {
                if (!widgets.button(listing.label, .{ .enabled = launcher.canPlay(), .id = index })) continue;
                view.list = listing;
                view.go = .listing;
            }
        }
        if (view.go != null) screen.* = .{};
    }

    fn drawState(screen: *const LaunchOptions, view: *View) void {
        const launcher = view.launcher;
        const installation = launcher.installation() orelse return widgets.text(gui.fill(strings.launch_options.no_game, .{ .game = launcher.game.name }));
        if (screen.refused) |*refused| if (refused.option.refusal(.{ .text = refused.text() })) |reason| {
            return widgets.problem(gui.fill(strings.launch_options.refused, .{ .option = refused.option.field.label, .reason = reason }));
        };
        if (launcher.notice) |notice| if (notice.kind == .not_kept) return widgets.problem(notice.text);
        if (chosen_options.missingMods(launcher)) |words| return widgets.problem(words);
        widgets.text(gui.fill(strings.launch_options.about, .{ .name = installation.name }));
    }

    fn drawOptions(screen: *LaunchOptions, view: *View) void {
        const installation = view.launcher.installation() orelse return;
        const options = installation.game.launch_options;
        const rows = gui.frameArena().alloc(form.Row, options.len) catch @panic("out of memory");
        for (rows, options) |*row, option| {
            row.* = .{ .field = &option.field, .value = valueOf(installation.options, option) };
            // Shown for the player to correct it.
            if (screen.refused) |*refused| if (refused.option == option) {
                row.value = .{ .text = refused.text() };
            };
        }
        const event = screen.form.draw(rows) orelse return;
        const option = options[event.row];
        const value = switch (event.what) {
            .changed => |value| value,
            // No option is a path, and no row is given what to put it back to.
            .pick, .reset => return,
        };
        if (option.refusal(value) != null) {
            var refused: Refused = .{ .option = option, .buffer = undefined, .len = value.text.len };
            @memcpy(refused.buffer[0..refused.len], value.text);
            screen.refused = refused;
            return;
        }
        if (screen.refused) |refused| if (refused.option == option) {
            screen.refused = null;
        };
        view.set_launch_option = .{ .option = option, .value = value };
    }
};
