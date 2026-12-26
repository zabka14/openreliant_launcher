//! The first start: one question, where the game is, and an answer for each way to add it. The engine is
//! made ready meanwhile, in the line at the bottom. The home screen shows it for as long as there is no
//! installation.

const std = @import("std");

const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Slots = @import("../ui/layout.zig").Slots;
const pages = @import("../ui/page.zig");
const Page = pages.Page;
const widgets = @import("../ui/widgets.zig");
const add = @import("add.zig");
const engine_line = @import("engine_line.zig");
const View = @import("view.zig").View;

const texts = strings.first;

const Answer = enum {
    images,
    drive,
    folder,

    fn words(answer: Answer) struct { []const u8, []const u8 } {
        return switch (answer) {
            .images => .{ texts.images, texts.images_what },
            .drive => .{ texts.drive, texts.drive_what },
            .folder => .{ texts.folder, texts.folder_what },
        };
    }

    fn way(answer: Answer) add.Add {
        return switch (answer) {
            .images, .drive => .discs,
            .folder => .folder,
        };
    }
};

comptime {
    // The question has an answer for every way to add the game.
    for (std.enums.values(add.Add)) |way| {
        for (std.enums.values(Answer)) |answer| {
            if (answer.way() == way) break;
        } else @compileError("no answer for a way to add the game");
    }
}

pub fn draw(view: *View) void {
    const launcher = view.launcher;
    var slots: Slots = .initMany(&.{ .title, .content, .progress });
    // The answers keep the room of the text, until there is something to say.
    const said = if (launcher.notice) |notice| notice.text else null;
    if (said != null) slots.insert(.text);
    pages.shown = "##first";
    const page: Page = .begin(slots);
    defer page.end();
    {
        page.open(.title);
        defer page.close();
        widgets.title(texts.title);
    }
    if (said) |words| {
        page.open(.text);
        defer page.close();
        widgets.problem(words);
    }
    {
        page.open(.content);
        defer page.close();
        for (std.enums.values(Answer)) |answer| {
            const name, const what = answer.words();
            if (!widgets.answer(name, gui.fill(what, .{ .game = launcher.game.name }), launcher.canPick())) continue;
            view.source = switch (answer) {
                .images => .images,
                .drive => .drive,
                .folder => .any,
            };
            answer.way().ask(view);
        }
        drawFooter(view, false);
    }
    page.open(.progress);
    defer page.close();
    engine_line.draw(view);
}

/// The last line of this screen and the home screen: the launcher's version, and links to what isn't
/// needed to play. A newer launcher has a line above.
pub fn drawFooter(view: *View, has_folder: bool) void {
    if (view.launcher.own.newer(view.version)) |newer| {
        const words = strings.about;
        widgets.noteBeforeLinks(gui.fill(words.available, .{ .name = strings.launcher.name, .version = gui.print("{f}", .{newer.version}) }));
        if (widgets.linkAfter(words.release_page, true)) view.open = .{ .page = newer.page };
    }
    widgets.noteBeforeLinks(gui.fill(strings.launcher.about, .{ .version = view.version }));
    if (widgets.linkAfter(strings.versions.open, true)) view.go = .versions;
    if (has_folder and widgets.linkAfter(strings.actions.open_folder, true)) {
        view.open = .{ .folder = view.launcher.installation().?.folder };
    }
    if (widgets.linkAfter(strings.preferences.open, true)) view.go = .preferences;
    if (widgets.linkAfter(strings.about.open, true)) view.go = .about;
}

const testing = std.testing;
const c = @import("c");
const Launcher = @import("../core/launcher.zig").Launcher;
const Settings = @import("../core/settings.zig").Settings;
const stand_in = @import("../core/stand_in.zig");
const Bench = @import("../ui/form.zig").Bench;
const Home = @import("home.zig").Home;

/// Draws the home screen, and returns what the player asked for.
fn frame(launcher: *const Launcher) ?View {
    gui.newFrame();
    c.ImGui_NewFrame();
    defer c.ImGui_EndFrame();
    var home: Home = .{};
    var view: View = .{ .launcher = launcher, .version = "1.0.0" };
    home.draw(&view);
    return if (view.go != null or view.pick != null) view else null;
}

/// Presses a key and lets it go.
fn tap(launcher: *const Launcher, key: c.ImGuiKey) ?View {
    var asked: ?View = null;
    for ([_]bool{ true, false }) |down| {
        c.ImGuiIO_AddKeyEvent(c.ImGui_GetIO(), key, down);
        for (0..2) |_| asked = frame(launcher) orelse asked;
    }
    return asked;
}

test "without a game, the keyboard alone gives each answer" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var launcher: Launcher = try .init(testing.allocator, testing.io, null, &settings, &.{&stand_in.game});
    defer launcher.deinit();
    for (std.enums.values(Answer), 1..) |answer, steps| {
        var bench: Bench = .begin();
        defer bench.end();
        // The window has the keyboard once it was drawn.
        for (0..2) |_| _ = frame(&launcher);
        for (0..steps) |_| try testing.expectEqual(null, tap(&launcher, c.ImGuiKey_Tab));
        const asked = tap(&launcher, c.ImGuiKey_Enter) orelse return error.TestNothingAsked;
        switch (answer) {
            .images => try testing.expect(asked.go == .install and asked.source == .images),
            .drive => try testing.expect(asked.go == .install and asked.source == .drive),
            .folder => try testing.expect(asked.pick.?.what == .game_folder),
        }
    }
}
