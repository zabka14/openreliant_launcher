//! The questions the launcher asks before something that can't be taken back: deleting the files of an
//! installation, which every screen that offers it asks, and closing while something would stop halfway.

const c = @import("c");

const Launcher = @import("../core/launcher.zig").Launcher;
const Installation = @import("../core/library.zig").Installation;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const pages = @import("../ui/page.zig");
const Page = pages.Page;
const widgets = @import("../ui/widgets.zig");

pub const Answer = enum { confirm, cancel };

/// Asks whether the files of `installation` are deleted, with the folder's full path. Null until the
/// player answers.
pub fn deletion(launcher: *const Launcher, installation: Installation) ?Answer {
    widgets.text(gui.fill(strings.library.confirm, .{ .folder = installation.folder }));
    widgets.problem(strings.library.confirm_what);
    if (launcher.mods()) |list| if (list.hasChanges()) widgets.problem(strings.library.confirm_mods);
    return buttons(strings.common.cancel, strings.library.delete);
}

/// Asks whether the launcher closes, on a page of its own: the program shows it in place of the current
/// screen (`src/app.zig`). Null until the player answers.
pub fn closing(launcher: *const Launcher, unfinished: Launcher.Unfinished) ?Answer {
    const texts = strings.closing;
    pages.shown = "##closing";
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
            .complete => gui.fill(texts.complete, .{ .game = launcher.game.name }),
            .copy => gui.fill(texts.copy, .{ .game = launcher.game.name }),
            .delete => gui.fill(texts.delete, .{ .game = launcher.game.name }),
            .mod => gui.fill(texts.mod, .{ .game = launcher.game.name }),
            .archive => gui.fill(texts.archive, .{ .engine = launcher.game.engine.name }),
            .download => gui.fill(texts.download, .{ .engine = launcher.game.engine.name }),
        });
    }
    page.open(.buttons);
    defer page.close();
    return buttons(texts.stay, texts.close);
}

/// The two answers, the safe one first. Escape is the safe one.
fn buttons(cancel: []const u8, confirm: []const u8) ?Answer {
    const canceled = widgets.button(cancel, .{ .kind = .main });
    const confirmed = widgets.button(confirm, .{});
    if (canceled or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return .cancel;
    return if (confirmed) .confirm else null;
}
