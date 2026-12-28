//! What went wrong, when it stops the player: what happened, why, what they can do, and the log. It
//! takes the place of the screen they are on, which is there again once they have read it. A problem that
//! stops nothing is told on that screen (`Problem.title` in `src/core/problem.zig` says which are which).

const c = @import("c");

const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const engine_line = @import("engine_line.zig");
const View = @import("view.zig").View;

const texts = strings.problem;

/// Draws `notice`, which has a title. Escape goes back.
pub fn draw(view: *View, notice: Launcher.Notice) void {
    const launcher = view.launcher;
    const engine = launcher.game.engine;
    const page: Page = .begin(.initMany(&.{ .title, .text, .buttons }));
    defer page.end();
    {
        page.open(.title);
        defer page.close();
        widgets.title(notice.title.?);
    }
    {
        page.open(.text);
        defer page.close();
        widgets.problem(notice.text);
        if (notice.said) |said| widgets.text(gui.fill(strings.installing.said, .{ .engine = engine.name, .text = said }));
        if (notice.kind == .completion_failed) widgets.text(gui.fill(strings.complete.kept, .{ .game = launcher.game.name }));
        if (notice.kind == .game_failed) widgets.text(gui.fill(texts.crash_advice, .{ .engine = engine.name }));
    }
    page.open(.buttons);
    defer page.close();
    // What the player can do comes first, and the way back last.
    var back: []const u8 = strings.common.back;
    var is_back_main = false;
    switch (notice.kind) {
        .install_failed, .install_unkept => if (widgets.button(strings.installing.again, .{ .kind = .main, .enter = true, .enabled = launcher.canPick() })) {
            // What it was given may be what is wrong, so the player sees it first.
            if (launcher.installing) |installing| if (launcher.canResume(installing.id)) {
                view.resume_install = .{ .id = installing.id, .starts = false };
            };
            view.go = .install;
            view.dismiss = true;
        },
        .completion_failed => if (widgets.button(strings.installing.again, .{ .kind = .main, .enter = true, .enabled = launcher.canPick() })) {
            view.go = .complete;
            view.dismiss = true;
        },
        .game_failed => if (widgets.button(strings.home.again, .{ .kind = .main, .enter = true, .enabled = launcher.canPlay() })) {
            view.play = true;
        },
        .game_unstartable => {
            drawChooseEngine(view, true);
            if (widgets.button(strings.engine_line.download, .{ .enabled = launcher.canDownload() })) view.download = true;
        },
        // Asking again may be enough.
        .download_failed, .release_unready, .digest_wrong => {
            if (widgets.button(strings.installing.again, .{ .kind = .main, .enter = true, .enabled = launcher.canDownload() })) view.download = true;
            drawChooseEngine(view, false);
            back = texts.not_now;
        },
        // The installation stays on that version.
        .release_gone => {
            drawChooseEngine(view, true);
            if (widgets.button(strings.actions.follow_updates, .{ .enabled = launcher.canPick() })) {
                view.manage_engine = true;
                view.dismiss = true;
            }
            back = texts.not_now;
        },
        .no_release, .release_too_old => {
            drawChooseEngine(view, true);
            if (widgets.button(texts.releases, .{})) view.open = .{ .page = engine.releases(gui.frameArena()) catch @panic("out of memory") };
            back = texts.not_now;
        },
        else => is_back_main = true,
    }
    if (notice.log) |path| if (widgets.button(strings.home.open_log, .{})) {
        view.open = .{ .file = path };
    };
    if (notice.report) |address| if (widgets.button(strings.home.report, .{})) {
        view.open = .{ .page = address };
    };
    const left = widgets.button(back, .{ .kind = if (is_back_main) .main else .other, .enter = is_back_main });
    if (left or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) view.dismiss = true;
}

fn drawChooseEngine(view: *View, main: bool) void {
    const launcher = view.launcher;
    const words = gui.fill(strings.actions.choose_engine, .{ .engine = launcher.game.engine.name });
    if (widgets.button(words, .{ .kind = if (main) .main else .other, .enter = main, .enabled = launcher.canPick() })) view.pick = engine_line.pick(launcher);
}

const std = @import("std");
const testing = std.testing;
const Settings = @import("../core/settings.zig").Settings;
const stand_in = @import("../core/stand_in.zig");
const Bench = @import("../ui/form.zig").Bench;

test "Escape leaves a problem, and the keyboard starts on what the player can do" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var launcher: Launcher = try .init(testing.allocator, testing.io, null, &settings, &.{&stand_in.game});
    defer launcher.deinit();
    try launcher.report(.{ .release_too_old = try .parse("1.0.2") });
    for ([_]c.ImGuiKey{ c.ImGuiKey_Escape, c.ImGuiKey_Enter }) |key| {
        var bench: Bench = .begin();
        defer bench.end();
        var dismissed = false;
        var picks = false;
        for ([_]?bool{ null, null, true, null, false, null }) |down| {
            if (down) |is_down| c.ImGuiIO_AddKeyEvent(c.ImGui_GetIO(), key, is_down);
            gui.newFrame();
            c.ImGui_NewFrame();
            defer c.ImGui_EndFrame();
            var view: View = .{ .launcher = &launcher, .version = "1.0.0" };
            draw(&view, launcher.notice.?);
            dismissed = dismissed or view.dismiss;
            picks = picks or view.pick != null;
        }
        try testing.expectEqual(key == c.ImGuiKey_Escape, dismissed);
        try testing.expectEqual(key == c.ImGuiKey_Enter, picks);
    }
}
