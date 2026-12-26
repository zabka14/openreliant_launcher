//! The settings the game keeps in its own file, as its description lists them.

const Launcher = @import("../core/launcher.zig").Launcher;
const Problem = @import("../core/problem.zig").Problem;
const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

pub const Settings = struct {
    form: form.Form = .{},

    pub fn draw(screen: *Settings, view: *View) void {
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(strings.settings.title);
        }
        {
            page.open(.text);
            defer page.close();
            drawState(view.launcher);
        }
        {
            page.open(.content);
            defer page.close();
            screen.drawSettings(view);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.common.back, .{})) view.go = .home;
        }
    }

    fn drawSettings(screen: *Settings, view: *View) void {
        const launcher = view.launcher;
        const file = if (launcher.game_settings) |*file| file else return;
        const settings = launcher.game.settings.?.settings;
        const rows = gui.frameArena().alloc(form.Row, settings.len) catch @panic("out of memory");
        for (rows, settings) |*row, *setting| row.* = .{
            .field = &setting.field,
            .value = setting.read(&file.document),
            .enabled = launcher.canSetGame(),
        };
        const event = screen.form.draw(rows) orelse return;
        const setting = &settings[event.row];
        switch (event.what) {
            .changed => |value| view.set = .{ .setting = setting, .value = value },
            .pick => |kind| view.pick = .{
                .what = .{ .game_setting = setting },
                .kind = switch (kind) {
                    .folder => .folder,
                    .file => .file,
                },
            },
        }
    }

    /// Whether the settings can be changed, and if not, why.
    fn drawState(launcher: *const Launcher) void {
        const game = launcher.game.name;
        if (launcher.notice) |notice| if (notice.kind == .game_settings_not_kept) return widgets.problem(notice.text);
        const file = launcher.game_settings orelse return widgets.text(gui.fill(strings.settings.no_game, .{ .game = game }));
        if (launcher.gameRuns()) return widgets.text(gui.fill(strings.settings.playing, .{ .game = game }));
        const installation = launcher.installation().?;
        const state = launcher.state() orelse return widgets.text(strings.home.checking);
        if (!state.allows(.change_settings)) return widgets.text(state.words(gui.frameArena(), installation, launcher.engine()) catch @panic("out of memory"));
        if (file.unread) |err| {
            const problem: Problem = .{ .game_settings_unread = .{ .file = file.name, .err = err } };
            return widgets.problem(problem.words(gui.frameArena(), launcher.game) catch @panic("out of memory"));
        }
        widgets.text(gui.fill(strings.settings.about, .{ .game = game, .folder = file.folder }));
    }
};
