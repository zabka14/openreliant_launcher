//! The repositories that the catalogue of mods is read from: their order, adding one and removing one.
//! Each change is written at once, and nothing is asked of the network here.

const std = @import("std");
const c = @import("c");

const Repository = @import("../core/catalogue.zig").Repository;
const Failure = @import("../core/catalogue.zig").Catalogue.Failure;
const Description = @import("../core/catalogue.zig").Description;
const Launcher = @import("../core/launcher.zig").Launcher;
const Problem = @import("../core/problem.zig").Problem;
const repository_list = @import("../core/repository_list.zig");
const strings = @import("../core/strings.zig");
const words = strings.repositories;
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const busy = @import("busy.zig");
const home = @import("home.zig");
const Said = @import("mods.zig").Said;
const View = @import("view.zig").View;

const name_width = 220;
const field_pad = 12;

pub const Repositories = struct {
    /// What the player types, with a NUL after it.
    name: [128]u8 = @splat(0),
    address: [2048]u8 = @splat(0),
    /// Why what they typed was refused, which is said until it is right.
    refused: ?repository_list.Refusal = null,
    /// Whether what they typed was asked for. It is kept until it is in the list.
    asked: bool = false,

    /// What the list shows, apart from the launcher that it comes from.
    const Shown = struct {
        description: Description,
        listed: []const Repository,
        failed: []const Failure = &.{},
        enabled: bool = true,
    };

    pub fn draw(screen: *Repositories, view: *View) void {
        const launcher = view.launcher;
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(words.title);
        }
        {
            page.open(.text);
            defer page.close();
            const said = screen.refusalWords() orelse situation(launcher);
            if (said.problem) widgets.problem(said.words) else widgets.text(said.words);
        }
        {
            page.open(.content);
            defer page.close();
            if (shownOf(launcher)) |shown| view.repositories = screen.drawContent(shown);
        }
        page.open(.buttons);
        defer page.close();
        if (launcher.catalogue.exists()) if (widgets.button(strings.catalogue.open, .{})) {
            view.go = .catalogue;
        };
        if (widgets.button(strings.common.back, .{})) view.go = .mods;
        if (view.go != null) screen.* = .{};
    }

    fn drawContent(screen: *Repositories, shown: Shown) ?repository_list.Edit {
        const listed = shown.listed;
        var edit: ?repository_list.Edit = null;
        for (listed, 0..) |one, at| {
            const failure: ?anyerror = for (shown.failed) |failure| {
                if (std.mem.eql(u8, failure.repository.name, one.name)) break failure.err;
            } else null;
            const pressed = widgets.row(.{
                .id = gui.print("{d}", .{at}),
                .label = one.name,
                .detail = one.url,
                .problem = if (failure) |err| gui.fill(words.unread, .{ .reason = strings.repositoryReason(err) }) else null,
                .buttons = &.{
                    .{ .words = words.up, .enabled = shown.enabled and at > 0 and repository_list.canMove(listed, at, at - 1) },
                    .{ .words = words.down, .enabled = shown.enabled and repository_list.canMove(listed, at, at + 1) },
                    .{ .words = words.remove, .enabled = shown.enabled },
                },
            }) orelse continue;
            // In the order of the buttons above.
            const Button = enum { up, down, remove };
            edit = switch (@as(Button, @fromBackingInt(@intCast(pressed)))) {
                .up => .{ .move = .{ .name = one.name, .to = listed[at - 1].name } },
                .down => .{ .move = .{ .name = one.name, .to = listed[at + 1].name } },
                .remove => .{ .remove = one.name },
            };
        }
        if (!repository_list.hasOfficial(listed, shown.description)) {
            if (widgets.button(words.add_official, .{ .enabled = shown.enabled })) edit = .add_official;
            widgets.endLine();
        }
        const added = screen.drawAdd(shown);
        // The player went on to something else.
        if (edit != null) screen.refused = null;
        return added orelse edit;
    }

    /// Said above the list, since what is under the fields may be out of sight.
    fn refusalWords(screen: *const Repositories) ?Said {
        return .{ .problem = true, .words = switch (screen.refused orelse return null) {
            .name_unwritable => words.name_unwritable,
            .name_taken => gui.fill(words.name_taken, .{ .name = trimmed(&screen.name) }),
            .not_address => words.not_address,
        } };
    }

    fn drawAdd(screen: *Repositories, shown: Shown) ?repository_list.Edit {
        const typed: Repository = .{ .name = trimmed(&screen.name), .url = trimmed(&screen.address) };
        if (screen.asked) {
            screen.asked = false;
            if (repository_list.find(shown.listed, typed.name) != null) screen.* = .{};
        }
        widgets.heading(words.add_title);
        c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, .{ .x = gui.px(field_pad), .y = (gui.px(widgets.button_height) - c.ImGui_GetFontSize()) / 2 });
        c.ImGui_BeginDisabled(!shown.enabled);
        const add_width = c.ImGui_CalcTextSize(words.add).x + 2 * c.ImGui_GetStyle().*.FramePadding.x;
        c.ImGui_SetNextItemWidth(gui.px(name_width));
        var entered = c.ImGui_InputTextWithHint("##name", words.name, &screen.name, screen.name.len, c.ImGuiInputTextFlags_EnterReturnsTrue);
        c.ImGui_SameLine();
        c.ImGui_SetNextItemWidth(@max(gui.px(widgets.least_field), c.ImGui_GetContentRegionAvail().x - add_width - c.ImGui_GetStyle().*.ItemSpacing.x));
        if (c.ImGui_InputTextWithHint("##address", words.address, &screen.address, screen.address.len, c.ImGuiInputTextFlags_EnterReturnsTrue)) entered = true;
        c.ImGui_SameLine();
        c.ImGui_EndDisabled();
        const new: Repository = .{ .name = trimmed(&screen.name), .url = trimmed(&screen.address) };
        const whole = new.name.len > 0 and new.url.len > 0;
        const wanted = widgets.button(words.add, .{ .enabled = shown.enabled and whole }) or (entered and whole and shown.enabled);
        c.ImGui_PopStyleVar();
        c.ImGui_NewLine();
        const refusal = if (whole) repository_list.refusal(shown.listed, new) else null;
        if (wanted or screen.refused != null) screen.refused = refusal;
        if (!wanted or refusal != null) return null;
        screen.asked = true;
        return .{ .add = .{ .name = gui.print("{s}", .{new.name}), .url = gui.print("{s}", .{new.url}) } };
    }
};

fn trimmed(typed: []const u8) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(typed, 0), " \t");
}

fn shownOf(launcher: *const Launcher) ?Repositories.Shown {
    const mods = (launcher.installation() orelse return null).game.mods orelse return null;
    // The list of a file that can't be read isn't known.
    if ((launcher.game_settings orelse return null).unread != null) return null;
    return .{
        .description = mods.repositories orelse return null,
        .listed = launcher.catalogue.repositories,
        .failed = if (launcher.catalogue.found()) |found| found.failed else &.{},
        .enabled = launcher.canSetRepositories(),
    };
}

/// What the player should know before the list: what went wrong, why nothing can be changed, or what
/// the list is for.
fn situation(launcher: *const Launcher) Said {
    if (launcher.notice) |notice| return .{ .words = notice.text, .problem = true };
    const installation = launcher.installation() orelse return .{ .words = gui.fill(strings.home.no_game, .{ .game = launcher.game.name }) };
    if (busy.words(launcher)) |what| return .{ .words = what };
    const state = launcher.state() orelse return .{ .words = strings.home.checking };
    if (!state.allows(.change_settings)) return .{ .words = state.words(gui.frameArena(), installation, launcher.engine()) catch @panic("out of memory") };
    if (launcher.game_settings) |file| if (file.unread) |err| {
        const problem: Problem = .{ .game_settings_unread = .{ .file = file.name, .err = err } };
        return .{ .words = problem.words(gui.frameArena(), launcher.game) catch @panic("out of memory"), .problem = true };
    };
    return .{ .words = if (launcher.catalogue.exists()) words.about else words.none };
}

const testing = std.testing;
const Bench = @import("../ui/form.zig").Bench;
const stand_in = @import("../core/stand_in.zig");

/// The screen's content without a window. The keyboard and the mouse act on it.
const Fixture = struct {
    bench: Bench,
    screen: Repositories = .{},
    edit: ?repository_list.Edit = null,

    fn frame(fixture: *Fixture, shown: Repositories.Shown) void {
        Bench.open();
        fixture.edit = fixture.screen.drawContent(shown);
        _ = Bench.shut();
    }

    fn click(fixture: *Fixture, shown: Repositories.Shown, x: f32, y: f32) ?repository_list.Edit {
        fixture.bench.move(x, y);
        for (0..2) |_| fixture.frame(shown);
        for ([_]bool{ true, false }) |down| {
            fixture.bench.press(down);
            fixture.frame(shown);
        }
        return fixture.edit;
    }

    /// Clicks down a column, and returns what each control there asked for, in words.
    fn clickDown(fixture: *Fixture, arena: std.mem.Allocator, shown: Repositories.Shown, x: f32) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var y: f32 = 4;
        while (y < 400) : (y += 40) if (fixture.click(shown, x, y)) |edit| switch (edit) {
            .move => |move| try out.print(arena, "{s}>{s} ", .{ move.name, move.to }),
            .remove => |name| try out.print(arena, "-{s} ", .{name}),
            .add => |new| try out.print(arena, "+{s}={s} ", .{ new.name, new.url }),
            .add_official => try out.print(arena, "{t} ", .{edit}),
        };
        return std.mem.trim(u8, out.items, " ");
    }
};

test "each row moves and removes its repository, and the official one can be put back" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    var fixture: Fixture = .{ .bench = .begin() };
    defer fixture.bench.end();
    const official = stand_in.mods.repositories.?.default;
    const listed: []const Repository = &.{ .{ .name = "a", .url = "https://a.test/" }, .{ .name = "b", .url = "https://b.test/" } };
    var shown: Repositories.Shown = .{ .description = stand_in.mods.repositories.?, .listed = listed };
    // The last button of a row, at the end of the line.
    try testing.expectEqualStrings("-a -b", try fixture.clickDown(memory.allocator(), shown, Bench.width - 40));
    try testing.expectEqualStrings("add_official", try fixture.clickDown(memory.allocator(), shown, 40));
    shown.enabled = false;
    for ([_]f32{ Bench.width - 40, 40 }) |x| try testing.expectEqualStrings("", try fixture.clickDown(memory.allocator(), shown, x));
    shown.enabled = true;
    shown.listed = &.{ listed[0], official };
    try testing.expectEqualStrings("", try fixture.clickDown(memory.allocator(), shown, 40));
    var moves: std.ArrayList(u8) = .empty;
    var x: f32 = Bench.width - 240;
    while (x < Bench.width - 90) : (x += 60) try moves.print(memory.allocator(), "{s} ", .{try fixture.clickDown(memory.allocator(), shown, x)});
    try testing.expect(std.mem.find(u8, moves.items, "a>official") != null);
    try testing.expect(std.mem.find(u8, moves.items, "official>a") != null);
}

test "what the player types is kept until it is in the list, and a refusal is said until it is right" {
    var fixture: Fixture = .{ .bench = .begin() };
    defer fixture.bench.end();
    const description = stand_in.mods.repositories.?;
    var shown: Repositories.Shown = .{ .description = description, .listed = &.{description.default} };
    const screen = &fixture.screen;
    @memcpy(screen.name[0..6], " mine ");
    @memcpy(screen.address[0..6], "a.test");
    // The button under the row of the official one, at the end of the line.
    var added: ?repository_list.Edit = null;
    var y: f32 = 60;
    while (screen.refused == null and y < 300) : (y += 10) added = fixture.click(shown, Bench.width - 20, y);
    y -= 10;
    try testing.expect(screen.refused == .not_address and added == null);
    @memcpy(screen.address[0..15], "https://a.test/");
    fixture.frame(shown);
    try testing.expect(screen.refused == null);
    added = fixture.click(shown, Bench.width - 20, y);
    try testing.expectEqualStrings("mine", added.?.add.name);
    try testing.expectEqualStrings("https://a.test/", added.?.add.url);
    // It wasn't written.
    fixture.frame(shown);
    try testing.expectEqualStrings(" mine ", std.mem.sliceTo(&screen.name, 0));
    _ = fixture.click(shown, Bench.width - 20, y);
    shown.listed = &.{ description.default, .{ .name = "mine", .url = "https://a.test/" } };
    fixture.frame(shown);
    try testing.expectEqualStrings("", std.mem.sliceTo(&screen.name, 0));
}
