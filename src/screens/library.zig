//! The installations, for a player who has several: the one picked here is the one the other screens
//! are about.

const std = @import("std");
const c = @import("c");

const Installation = @import("../core/library.zig").Installation;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const form = @import("../ui/form.zig");
const list = @import("../ui/list.zig");
const Slots = @import("../ui/layout.zig").Slots;
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const add = @import("add.zig");
const confirm = @import("confirm.zig");
const busy = @import("busy.zig");
const home = @import("home.zig");
const pin = @import("pin.zig");
const View = @import("view.zig").View;

pub const Library = struct {
    /// The name being changed, of the installation shown.
    renaming: ?list.NameField = null,
    version: form.Form = .{},
    /// Whether the player is asked to confirm that the files of the installation shown are deleted.
    confirming: bool = false,
    /// Whether that question was drawn at the last frame.
    asked: bool = false,
    /// The id of the installation shown at the last frame, in the list's memory. Null before the
    /// screen is drawn.
    shown: ?[]const u8 = null,

    pub fn draw(screen: *Library, view: *View) void {
        const launcher = view.launcher;
        var slots: Slots = .initMany(&.{ .title, .text, .content, .buttons });
        if (launcher.copying != null) slots.insert(.progress);
        const page: Page = .begin(slots);
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(strings.library.title);
        }
        {
            page.open(.text);
            defer page.close();
            if (launcher.notice) |notice|
                widgets.problem(notice.text)
            else
                widgets.text(busy.words(launcher) orelse
                    if (launcher.installation() == null) gui.fill(strings.home.no_game, .{ .game = launcher.game.name }) else strings.library.about);
        }
        {
            page.open(.content);
            defer page.close();
            screen.drawList(view);
        }
        if (launcher.copying) |copying| {
            page.open(.progress);
            defer page.close();
            home.Home.drawProgress(copying);
        }
        {
            page.open(.buttons);
            defer page.close();
            _ = busy.drawCancel(view);
            if (widgets.button(strings.common.back, .{})) view.go = .home;
            add.buttons(view);
        }
        if (view.go != null) screen.* = .{};
    }

    fn drawList(screen: *Library, view: *View) void {
        const launcher = view.launcher;
        const shown = if (launcher.installation()) |installation| installation.id else null;
        // An added one is at the end, which may be out of sight.
        const changed = if (shown) |id| screen.shown == null or !std.mem.eql(u8, screen.shown.?, id) else true;
        if (changed) {
            screen.renaming = null;
            screen.confirming = false;
        }
        screen.shown = shown;
        for (launcher.library.items.items) |installation| {
            c.ImGui_PushID(gui.z(installation.id));
            defer c.ImGui_PopID();
            const selected = std.mem.eql(u8, installation.id, shown orelse "");
            const state = launcher.stateOf(installation);
            const pressed = list.row(.{
                .name = installation.name,
                .detail = if (installation.release) |release| gui.print("{s}, {s}", .{ installation.folder, release }) else installation.folder,
                .state = if (state) |known| known.label(gui.frameArena(), installation.game) catch @panic("out of memory") else strings.home.checking,
                .alert = if (state) |known| known.needsCare() else false,
                .selected = selected,
                .enabled = launcher.canPick(),
            });
            if (selected) {
                const asked = screen.confirming;
                screen.drawActions(view, installation);
                // The question is taller than the buttons it takes the place of.
                if (changed or (asked and !screen.asked)) c.ImGui_SetScrollHereY(1);
                screen.asked = asked;
            } else if (pressed) view.select = installation.id;
        }
    }

    /// Whether the installation shown follows updates or stays on a version.
    fn drawVersion(screen: *Library, view: *View) void {
        const row = pin.row(view.launcher, .shown, "") orelse return;
        const event = screen.version.draw(&.{row}) orelse return;
        switch (pin.chosen(event.what.changed.choice)) {
            .follow => view.manage_engine = true,
            .stay => |version| view.stay_on = version,
        }
    }

    /// What the player can do with the installation shown, under its row. What its state asks for is
    /// on the home screen.
    fn drawActions(screen: *Library, view: *View, installation: Installation) void {
        const launcher = view.launcher;
        c.ImGui_Dummy(.{ .x = 0, .y = 0 });
        c.ImGui_IndentEx(gui.px(14));
        defer c.ImGui_UnindentEx(gui.px(14));
        if (screen.renaming == null and !screen.confirming) screen.drawVersion(view);
        // Ends the buttons' line.
        defer c.ImGui_NewLine();
        if (screen.renaming) |*field| {
            const event = field.draw(strings.common.save, strings.common.cancel) orelse return;
            if (event == .save) view.rename = gui.frameArena().dupe(u8, field.name()) catch @panic("out of memory");
            screen.renaming = null;
            return;
        }
        if (screen.confirming) {
            // What is asked about may have changed since.
            const answer = if (launcher.canPick() and installation.isDeletable()) confirm.deletion(launcher, installation) orelse return else .cancel;
            if (answer == .confirm) view.delete = true;
            screen.confirming = false;
            return;
        }
        if (widgets.button(strings.library.rename, .{})) screen.renaming = .init(installation.name);
        if (installation.isWhole()) if (widgets.button(strings.library.duplicate, .{ .enabled = launcher.canPick() })) {
            view.pick = .{ .what = .duplicate_folder, .kind = .folder, .start = std.fs.path.dirname(installation.folder) };
        };
        if (launcher.allowsCompletion()) if (widgets.button(strings.complete.open, .{ .enabled = launcher.canPick() })) {
            view.go = .complete;
        };
        // A folder that is gone can't be opened.
        const state = launcher.stateOf(installation);
        if (state == null or state.?.allows(.open_folder)) if (widgets.button(strings.actions.open_folder, .{})) {
            view.open = .{ .folder = installation.folder };
        };
        if (widgets.button(strings.actions.remove, .{ .enabled = launcher.canPick() })) view.remove = true;
        if (installation.isDeletable() and widgets.button(strings.library.delete, .{ .enabled = launcher.canPick() })) screen.confirming = true;
    }
};
