//! What the launcher is: its version and the engine's, the project's pages, and the licences of all
//! that is linked in it.

const std = @import("std");
const c = @import("c");
/// The build makes it, with the text of each licence (`build.zig`).
const notices = @import("notices");

const own_update = @import("../core/own_update.zig");
const releases = @import("../core/releases.zig");
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

pub const About = struct {
    /// The licence that is being read, by its place in the list.
    reading: ?usize = null,

    pub fn draw(screen: *About, view: *View) void {
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        const reading = screen.reading;
        {
            page.open(.title);
            defer page.close();
            widgets.title(if (reading) |index| notices.all[index].name else strings.about.title);
        }
        {
            page.open(.text);
            defer page.close();
            if (view.launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(if (reading != null) strings.about.license else situation(view));
        }
        {
            // The list and each licence keep a place of their own when they scroll.
            c.ImGui_PushIDInt(if (reading) |index| @intCast(index + 1) else 0);
            defer c.ImGui_PopID();
            page.open(.content);
            defer page.close();
            if (reading) |index| widgets.text(notices.all[index].text) else screen.drawAll(view);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.common.back, .{})) {
                if (reading != null) screen.reading = null else view.go = .home;
            }
            if (reading == null) drawActions(view);
        }
    }

    fn situation(view: *const View) []const u8 {
        const own = &view.launcher.own;
        if (own.looking != null) return strings.about.checking;
        if (own.newer(view.version)) |newer| return gui.fill(strings.about.available, .{ .name = strings.launcher.name, .version = gui.print("{f}", .{newer.version}) });
        if (own.failed) |err| return gui.fill(strings.about.check_failed, .{ .reason = strings.reason(err) });
        return if (own.answered) strings.about.latest else strings.about.free;
    }

    fn drawActions(view: *View) void {
        if (view.launcher.own.newer(view.version)) |newer| {
            if (widgets.button(strings.about.release_page, .{ .kind = .main })) view.open = .{ .page = newer.page };
        }
        if (view.launcher.canLookForLauncher()) {
            if (widgets.button(strings.about.check, .{})) view.look_for_launcher = true;
        }
    }

    fn drawAll(screen: *About, view: *View) void {
        const launcher = view.launcher;
        const engine = launcher.game.engine;
        widgets.heading(strings.about.versions);
        widgets.text(gui.fill(strings.about.program, .{ .name = strings.launcher.name, .version = view.version, .system = gui.print("{f}", .{releases.Target.host}) }));
        widgets.text(if (launcher.engine()) |installed|
            gui.fill(strings.about.engine, .{ .engine = engine.name, .version = gui.print("{f}", .{installed.version}) })
        else
            gui.fill(strings.about.no_engine, .{ .engine = engine.name }));
        widgets.gap();

        widgets.heading(strings.about.links);
        if (launcher.log) |log| if (widgets.row(.{ .id = log.path, .label = strings.about.log, .detail = log.path, .buttons = &.{.{ .words = strings.about.open_page }} }) != null) {
            view.open = .{ .file = log.path };
        };
        for ([_]struct { []const u8, []const u8 }{
            .{ strings.about.project, own_update.project },
            .{ strings.about.report, own_update.report },
            .{ gui.fill(strings.about.engine_project, .{ .engine = engine.name }), releases.projectPage(gui.frameArena(), engine.repository) catch @panic("out of memory") },
        }) |line| {
            const words, const address = line;
            if (widgets.row(.{ .id = address, .label = words, .detail = address, .buttons = &.{.{ .words = strings.about.open_page }} }) != null) view.open = .{ .page = address };
        }

        widgets.heading(strings.about.licenses);
        for (&notices.all, 0..) |*notice, index| {
            if (widgets.row(.{ .id = notice.name, .label = notice.name, .buttons = &.{.{ .words = strings.about.read }} }) != null) screen.reading = index;
        }
    }
};

test "the licences of what is linked in can be read without the archive's files" {
    try std.testing.expect(notices.all.len > 5);
    for (&notices.all) |*notice| {
        try std.testing.expect(notice.name.len > 0);
        try std.testing.expect(notice.text.len > 500);
        try std.testing.expect(std.unicode.utf8ValidateSlice(notice.text));
    }
}
