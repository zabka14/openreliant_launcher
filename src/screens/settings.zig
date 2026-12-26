//! The settings the game keeps in its own file, as its description lists them, a page at a time.

const std = @import("std");
const c = @import("c");

const Field = @import("../core/field.zig").Field;
const Setting = @import("../core/game_settings.zig").Setting;
const Launcher = @import("../core/launcher.zig").Launcher;
const Problem = @import("../core/problem.zig").Problem;
const sheets = @import("../core/sheet.zig");
const Sheet = sheets.Sheet;
const strings = @import("../core/strings.zig");
const form = @import("../ui/form.zig");
const gui = @import("../ui/gui.zig");
const Slots = @import("../ui/layout.zig").Slots;
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

pub const Settings = struct {
    form: form.Form = .{},
    /// The place of the page shown.
    page: usize = 0,
    /// Whether the player is asked to confirm that every setting goes back to its default.
    asking: bool = false,

    pub fn draw(screen: *Settings, view: *View) void {
        const launcher = view.launcher;
        if (!launcher.canSetGame()) screen.asking = false;
        // The rows get the room of the text while there is nothing to say.
        const state = screen.stateWords(launcher);
        var slots: Slots = .initMany(&.{ .title, .content, .buttons });
        if (state != null) slots.insert(.text);
        const page: Page = .begin(slots);
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(strings.settings.title);
        }
        if (state) |words| {
            page.open(.text);
            defer page.close();
            if (words.wrong) widgets.problem(words.words) else widgets.text(words.words);
        }
        {
            page.open(.content);
            defer page.close();
            if (launcher.sheet()) |sheet| if (screen.drawSheet(sheet, .{
                .machine = view.machine,
                .enabled = launcher.canSetGame() and !screen.asking,
                .engine = launcher.game.engine.name,
                .about = gui.fill(strings.settings.about, .{ .game = launcher.game.name, .folder = launcher.game_settings.?.folder }),
            })) |asked| switch (asked) {
                .wish => |wish| view.set = wish,
                .pick => |pick| view.pick = .{ .what = .{ .game_setting = pick.setting }, .kind = switch (pick.kind) {
                    .folder => .folder,
                    .file => .file,
                } },
            };
        }
        {
            page.open(.buttons);
            defer page.close();
            screen.drawButtons(view);
        }
    }

    fn drawButtons(screen: *Settings, view: *View) void {
        if (screen.asking) {
            // Where the button that asked was, so that a double click changes nothing.
            if (widgets.button(strings.common.cancel, .{ .width = 160 })) screen.asking = false;
            if (widgets.button(strings.settings.reset_all, .{ .kind = .main })) {
                view.set = .reset_all;
                screen.asking = false;
            }
            return;
        }
        if (widgets.button(strings.common.back, .{})) view.go = .home;
        const sheet = view.launcher.sheet() orelse return;
        if (widgets.button(strings.settings.reset_all, .{ .enabled = view.launcher.canSetGame() and sheet.isAnyChanged() })) screen.asking = true;
    }

    const Around = struct {
        machine: sheets.Machine = .{},
        enabled: bool = true,
        engine: []const u8 = "",
        about: []const u8 = "",
    };

    const Asked = union(enum) {
        wish: Sheet.Wish,
        pick: struct { setting: *const Setting, kind: Field.Path },
    };

    /// Draws the names of the pages and the rows of the one shown, and returns what the player asked.
    fn drawSheet(screen: *Settings, sheet: Sheet, around: Around) ?Asked {
        const arena = gui.frameArena();
        const pages = sheet.pages(arena) catch @panic("out of memory");
        if (pages.len == 0) return null;
        screen.page = @min(screen.page, pages.len - 1);
        if (pages.len > 1) if (widgets.tabs(pages, screen.page)) |chosen| {
            screen.page = chosen;
        };
        c.ImGui_Dummy(.{ .x = 0, .y = gui.px(4) });

        // Each page keeps how far it is scrolled.
        c.ImGui_PushIDInt(@intCast(screen.page));
        defer c.ImGui_PopID();
        _ = c.ImGui_BeginChild("##rows", .{ .x = 0, .y = 0 }, c.ImGuiChildFlags_NavFlattened, 0);
        defer c.ImGui_EndChild();
        const last = screen.page == pages.len - 1;
        const rows = sheet.rows(arena, pages[screen.page], around.machine) catch @panic("out of memory");
        const shown = arena.alloc(form.Row, rows.len) catch @panic("out of memory");
        for (shown, rows) |*to, row| to.* = .{
            .field = row.field,
            .value = row.value,
            .enabled = around.enabled and row.lacks == null,
            .wrong = row.refused != null,
            .put_back = row.put_back,
            .can_put_back = around.enabled,
            .remarks = remarksOf(row),
        };
        const event = screen.form.draw(shown);
        if (last) if (sheet.version) |version| {
            const unknown = sheet.unknownToEngine(arena) catch @panic("out of memory");
            c.ImGui_PushTextWrapPos(0);
            defer c.ImGui_PopTextWrapPos();
            if (unknown.len > 0) widgets.note(gui.fill(strings.settings.too_new, .{
                .engine = around.engine,
                .version = gui.print("{f}", .{version}),
                .settings = std.mem.join(arena, ", ", unknown) catch @panic("out of memory"),
            }));
        };
        {
            c.ImGui_PushTextWrapPos(0);
            defer c.ImGui_PopTextWrapPos();
            widgets.note(around.about);
        }
        const what = event orelse return null;
        const row = rows[what.row];
        return switch (what.what) {
            .changed => |value| .{ .wish = row.wish(value) },
            .reset => .{ .wish = .{ .reset = row.what.setting } },
            .pick => |kind| .{ .pick = .{ .setting = row.what.setting, .kind = kind } },
        };
    }

    fn remarksOf(row: sheets.Row) []const form.Remark {
        var list: std.ArrayList(form.Remark) = .empty;
        if (row.refused) |refused| add(&list, .{
            .words = gui.fill(if (refused.used) strings.settings.past else strings.settings.ignored, .{ .value = gui.print("\"{s}\"", .{refused.written}) }),
            .wrong = true,
        });
        if (row.lacks) |what| add(&list, .{ .words = gui.fill(strings.settings.needs, .{ .what = what }) });
        // What it lacks comes first: the display matters once it has that.
        if (row.no_hdr and row.lacks == null) add(&list, .{ .words = strings.settings.no_hdr });
        if (row.note) |words| add(&list, .{ .words = words });
        return list.items;
    }

    fn add(list: *std.ArrayList(form.Remark), remark: form.Remark) void {
        list.append(gui.frameArena(), remark) catch @panic("out of memory");
    }

    const State = struct { words: []const u8, wrong: bool = false };

    /// What the player must know before the settings: a question, or why they can't be changed. Null
    /// when there is nothing.
    fn stateWords(screen: *const Settings, launcher: *const Launcher) ?State {
        const game = launcher.game.name;
        const arena = gui.frameArena();
        if (screen.asking) return .{ .words = strings.settings.ask_reset };
        if (launcher.notice) |notice| if (notice.kind == .game_settings_not_kept) return .{ .words = notice.text, .wrong = true };
        const file = launcher.game_settings orelse return .{ .words = gui.fill(strings.settings.no_game, .{ .game = game }) };
        if (launcher.gameRuns()) return .{ .words = gui.fill(strings.settings.playing, .{ .game = game }) };
        const installation = launcher.installation().?;
        const state = launcher.state() orelse return .{ .words = strings.home.checking };
        if (!state.allows(.change_settings)) return .{ .words = state.words(arena, installation, launcher.engine()) catch @panic("out of memory") };
        if (file.unread) |err| {
            const problem: Problem = .{ .game_settings_unread = .{ .file = file.name, .err = err } };
            return .{ .words = problem.words(arena, launcher.game) catch @panic("out of memory"), .wrong = true };
        }
        return null;
    }
};

const testing = std.testing;
const stand_in = @import("../core/stand_in.zig");
const Document = @import("../core/profile.zig").Document;

/// The settings drawn without a window, and the mouse.
const Bench = struct {
    screen: Settings = .{},
    asked: ?Settings.Asked = null,
    around: Settings.Around = .{},

    fn frame(bench: *Bench, sheet: Sheet) bool {
        form.Bench.open();
        bench.asked = bench.screen.drawSheet(sheet, bench.around);
        return form.Bench.shut();
    }

    /// Clicks the first control under the point.
    fn click(bench: *Bench, sheet: Sheet, x: f32, from: f32) !f32 {
        const mouse = c.ImGui_GetIO();
        var y = from;
        const found = while (y < 600) : (y += 4) {
            c.ImGuiIO_AddMousePosEvent(mouse, x, y);
            _ = bench.frame(sheet);
            if (bench.frame(sheet)) break y + 4;
        } else return error.TestNoControl;
        for ([_]bool{ true, false }) |down| {
            c.ImGuiIO_AddMouseButtonEvent(mouse, 0, down);
            _ = bench.frame(sheet);
            if (bench.asked != null) break;
        }
        c.ImGuiIO_AddMouseButtonEvent(mouse, 0, false);
        return found;
    }
};

test "the player goes from page to page, and puts a setting back" {
    var ui: form.Bench = .begin();
    defer ui.end();
    var document: Document = try .parse(testing.allocator, "[Sound]\nMusic=64\n[Look]\nFast=1\n");
    defer document.deinit();
    const sheet: Sheet = .{ .description = &stand_in.game.settings.?, .document = &document, .version = null };
    var bench: Bench = .{};
    // The second page's name is right of the first's.
    _ = try bench.click(sheet, 90, 0);
    try testing.expectEqual(1, bench.screen.page);
    try testing.expectEqual(null, bench.asked);
    // The switch, then the button under it.
    const x = form.Bench.width - 330;
    const y = try bench.click(sheet, x, 50);
    try testing.expect(!bench.asked.?.wish.set.value.toggle);
    _ = bench.frame(sheet);
    _ = try bench.click(sheet, x, y + 30);
    try testing.expectEqualStrings("Fast", bench.asked.?.wish.reset.key);
    _ = bench.frame(sheet);
    // Nothing can be asked for while the settings can't be changed.
    bench.around.enabled = false;
    _ = try bench.click(sheet, x, 50);
    try testing.expectEqual(null, bench.asked);
}
