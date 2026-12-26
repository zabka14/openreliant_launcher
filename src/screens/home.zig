//! The home screen: the game's folder, the engine, and Play.

const std = @import("std");
const builtin = @import("builtin");

const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const view_file = @import("view.zig");
const View = view_file.View;

/// Programs have an extension on Windows alone.
const program_filters: []const view_file.Pick.Filter = if (builtin.os.tag == .windows) &.{
    .{ .name = strings.files.programs, .pattern = std.mem.trimStart(u8, builtin.target.exeFileExt(), ".") },
    .{ .name = strings.files.all, .pattern = "*" },
} else &.{};

pub const Home = struct {
    pub fn draw(_: *Home, view: *View) void {
        const launcher = view.launcher;
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(launcher.game.name);
        }
        {
            page.open(.text);
            defer page.close();
            if (launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(state(launcher));
        }
        {
            page.open(.content);
            defer page.close();
            drawChoices(view);
            widgets.note(gui.fill(strings.launcher.about, .{ .version = view.version }));
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.common.play, .{ .kind = .main, .enabled = launcher.canPlay() })) view.play = true;
            if (launcher.game.settings != null) {
                if (widgets.button(strings.home.settings, .{ .enabled = launcher.installation() != null })) view.go = .settings;
            }
            if (launcher.notice) |notice| {
                if (notice.log) |path| if (widgets.button(strings.home.open_log, .{})) {
                    view.open = .{ .file = path };
                };
                if (notice.report) |address| if (widgets.button(strings.home.report, .{})) {
                    view.open = .{ .page = address };
                };
            }
        }
    }

    fn drawChoices(view: *View) void {
        const launcher = view.launcher;
        const installation = launcher.installation();
        if (widgets.choice(.{
            .label = strings.home.folder,
            .value = if (installation) |installed| installed.folder else null,
            .none = strings.home.none,
            .button = if (installation == null) strings.common.choose else strings.common.change,
            .enabled = launcher.canPick(),
        })) view.pick = .{
            .what = .game_folder,
            .kind = .folder,
            .start = if (installation) |installed| installed.folder else null,
        };
        const engine = launcher.engine();
        if (widgets.choice(.{
            .label = launcher.game.engine.name,
            .value = if (engine) |installed| gui.fill(strings.common.version, .{ .version = gui.print("{f}", .{installed.version}) }) else null,
            .none = strings.home.none,
            .detail = if (engine) |installed| installed.program else null,
            .button = if (engine == null) strings.common.choose else strings.common.change,
            .enabled = launcher.canPick(),
        })) view.pick = .{
            .what = .engine_program,
            .kind = .file,
            .filters = program_filters,
            .start = if (engine) |installed| std.fs.path.dirname(installed.program) else null,
        };
    }

    /// Where the player is, when nothing went wrong.
    fn state(launcher: *const Launcher) []const u8 {
        const game = launcher.game.name;
        const engine = launcher.game.engine.name;
        if (launcher.gameRuns()) return gui.fill(strings.home.playing, .{ .game = game });
        if (launcher.checking != null) return strings.home.checking;
        if (launcher.installation() == null) return gui.fill(strings.home.no_game, .{ .game = game });
        if (launcher.engine() == null) return gui.fill(strings.home.no_engine, .{ .engine = engine, .game = game });
        return strings.home.ready;
    }
};
