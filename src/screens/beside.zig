//! The question about the engine that came with a game the player just added: who looks after the
//! engine. The program shows it in place of the current screen (`src/app.zig`), as adding a game starts
//! from several.

const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const pages = @import("../ui/page.zig");
const Page = pages.Page;
const widgets = @import("../ui/widgets.zig");

pub const Answer = enum {
    /// The launcher looks after the engine, and leaves the one that is there alone.
    manage,
    /// The one that is there plays the game.
    use,
};

/// Asks about the engine that came with the installation shown. Null until the player answers.
pub fn draw(launcher: *const Launcher) ?Answer {
    const texts = strings.beside;
    const found = launcher.beside.?;
    const engine = launcher.game.engine;
    const usable = found.answer == .version;
    pages.shown = "##beside";
    const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
    defer page.end();
    {
        page.open(.title);
        defer page.close();
        widgets.title(gui.fill(texts.title, .{ .engine = engine.name }));
    }
    {
        page.open(.text);
        defer page.close();
        switch (found.answer) {
            .version => |version| widgets.text(gui.fill(texts.found, .{ .engine = engine.name, .version = gui.print("{f}", .{version}), .file = found.program })),
            .too_old => |version| widgets.problem(gui.fill(texts.too_old, .{
                .engine = engine.name,
                .version = gui.print("{f}", .{version}),
                .minimum = gui.print("{f}", .{engine.minimum}),
                .file = found.program,
            })),
            .stranger => widgets.problem(gui.fill(texts.stranger, .{ .engine = engine.name, .file = found.program })),
            .unstartable => |err| widgets.problem(gui.fill(texts.unstartable, .{ .file = found.program, .reason = strings.reason(err) })),
        }
    }
    {
        page.open(.content);
        defer page.close();
        widgets.heading(if (usable) texts.manage_recommended else texts.manage);
        widgets.text(gui.fill(texts.manage_what, .{ .engine = engine.name }));
        if (usable) {
            widgets.gap();
            widgets.heading(texts.use);
            widgets.text(texts.use_what);
        }
    }
    page.open(.buttons);
    defer page.close();
    if (widgets.button(texts.manage, .{ .kind = .main, .width = 240, .enabled = launcher.canPick() })) return .manage;
    if (usable and widgets.button(texts.use, .{ .enabled = launcher.canPick() })) return .use;
    return null;
}
