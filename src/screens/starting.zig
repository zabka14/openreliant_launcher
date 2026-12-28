//! Shown in place of the other screens while the game is about to start as the launcher opens. It is
//! the way into the launcher for the player who asked for that.

const c = @import("c");

const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const chosen_options = @import("chosen_options.zig");
const View = @import("view.zig").View;

pub const StartingScreen = struct {
    pub fn draw(_: *StartingScreen, view: *View) void {
        const launcher = view.launcher;
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(launcher.game.name);
        }
        const seconds = launcher.secondsToStart();
        {
            page.open(.text);
            defer page.close();
            widgets.text(if (seconds) |left| gui.fill(strings.starting.soon, .{ .game = launcher.game.name, .seconds = gui.print("{d}", .{left}) }) else if (launcher.getting != null) gui.fill(strings.starting.updating, .{ .engine = launcher.game.engine.name }) else strings.starting.checking);
        }
        {
            page.open(.content);
            defer page.close();
            widgets.text(strings.starting.why);
            chosen_options.draw(launcher);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.starting.now, .{ .kind = .main, .enabled = seconds != null })) view.start_now = true;
            if (widgets.button(strings.starting.stay, .{}) or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) view.cancel_start = true;
        }
    }
};
