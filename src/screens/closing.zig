//! The question before the launcher closes while it is at something that would stop halfway. The
//! program shows it in place of the current screen (`src/app.zig`).

const c = @import("c");

const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");

const texts = strings.closing;

pub const Answer = enum { close, stay };

/// Draws the question. Null until the player answers. Escape stays.
pub fn draw(launcher: *const Launcher, unfinished: Launcher.Unfinished) ?Answer {
    const page: Page = .begin(.initMany(&.{ .title, .text, .buttons }));
    defer page.end();
    {
        page.open(.title);
        defer page.close();
        widgets.title(texts.title);
    }
    {
        page.open(.text);
        defer page.close();
        widgets.text(switch (unfinished) {
            .install => gui.fill(texts.install, .{ .game = launcher.game.name }),
            .copy => gui.fill(texts.copy, .{ .game = launcher.game.name }),
            .download => gui.fill(texts.download, .{ .engine = launcher.game.engine.name }),
        });
    }
    page.open(.buttons);
    defer page.close();
    const stays = widgets.button(texts.stay, .{ .kind = .main });
    const closes = widgets.button(texts.close, .{});
    if (stays or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return .stay;
    return if (closes) .close else null;
}
