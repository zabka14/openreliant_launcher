//! The home screen: the game, and Play. Nothing can be installed or played yet, so it is empty.

const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

pub const Home = struct {
    pub fn draw(_: *Home, view: *View) void {
        const page: Page = .begin(.initMany(&.{ .title, .text, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(view.game.name);
        }
        {
            page.open(.text);
            defer page.close();
            widgets.text(strings.home.empty);
            widgets.note(strings.fill(gui.frameArena(), strings.launcher.version, .{ .version = view.version }) catch "");
        }
        {
            page.open(.buttons);
            defer page.close();
            _ = widgets.button(strings.common.play, .{ .kind = .main, .enabled = false });
        }
    }
};
