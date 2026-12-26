//! The mods of the installation shown: which are on, the order they load in, and what is wrong with
//! the ones that won't load. What the player changes waits until they apply it.

const std = @import("std");
const c = @import("c");

const Launcher = @import("../core/launcher.zig").Launcher;
const ModList = @import("../core/mod_list.zig").ModList;
const Item = @import("../core/mod_order.zig").Item;
const Status = @import("../core/mod_order.zig").Status;
const Problem = @import("../core/problem.zig").Problem;
const strings = @import("../core/strings.zig");
const words = strings.mods;
const gui = @import("../ui/gui.zig");
const layout = @import("../ui/layout.zig");
const mod_row = @import("../ui/mod_row.zig");
const Page = @import("../ui/page.zig").Page;
const theme = @import("../ui/theme.zig");
const widgets = @import("../ui/widgets.zig");
const home = @import("home.zig");
const View = @import("view.zig").View;

const list_share = 0.58;
const column_gap = 20;
const picture_height = 150;
const filter_width = 200;

pub const Mods = struct {
    filter: Filter = .all,
    /// What the player looks for, with a NUL after it.
    search: [128]u8 = @splat(0),

    const Filter = enum { all, on, off };

    pub fn draw(screen: *Mods, view: *View) void {
        const launcher = view.launcher;
        const list = launcher.mods();
        // Opened without the home screen, such as from the command line.
        if (list == null and launcher.installation() != null and launcher.game.mods != null) view.mods = .read;
        const said = situation(launcher);
        var slots: layout.Slots = .initMany(&.{ .title, .content, .buttons });
        if (said != null) slots.insert(.text);
        const page: Page = .begin(slots);
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(words.title);
        }
        if (said) |what| {
            page.open(.text);
            defer page.close();
            if (what.problem) widgets.problem(what.words) else widgets.text(what.words);
        }
        {
            page.open(.content);
            defer page.close();
            if (list) |known| if (known.isRead()) screen.drawContent(view, known);
        }
        {
            page.open(.buttons);
            defer page.close();
            const changed = if (list) |known| known.hasChanges() else false;
            if (widgets.button(words.apply, .{ .kind = .main, .enabled = changed and launcher.canSetGame() })) view.mods = .apply;
            if (widgets.button(words.cancel, .{ .enabled = changed })) view.mods = .cancel;
            if (widgets.button(words.refresh, .{ .enabled = list != null and list.?.reading == null })) view.mods = .read;
            if (widgets.button(strings.common.back, .{})) view.go = .home;
        }
    }

    fn drawContent(screen: *Mods, view: *View, list: *const ModList) void {
        if (list.listing.mods.len == 0) {
            if (list.unread == null) widgets.text(gui.fill(words.none, .{ .folder = list.description.folder }));
            return;
        }
        const room = c.ImGui_GetContentRegionAvail();
        const list_width = @round(room.x * list_share);
        _ = c.ImGui_BeginChild("##left", .{ .x = list_width, .y = room.y }, c.ImGuiChildFlags_NavFlattened, 0);
        screen.drawFilter();
        _ = c.ImGui_BeginChild("##rows", .{ .x = 0, .y = 0 }, c.ImGuiChildFlags_NavFlattened, 0);
        screen.drawRows(view, list);
        mod_row.scrollToDragged();
        c.ImGui_EndChild();
        c.ImGui_EndChild();
        c.ImGui_SameLineEx(0, gui.px(column_gap));
        _ = c.ImGui_BeginChild("##details", .{ .x = 0, .y = room.y }, c.ImGuiChildFlags_NavFlattened, 0);
        if (list.chosenPlace()) |at| drawDetails(view, list, at);
        c.ImGui_EndChild();
    }

    fn drawFilter(screen: *Mods) void {
        inline for (comptime std.enums.values(Filter)) |filter| {
            const active = screen.filter == filter;
            if (active) c.ImGui_PushStyleColor(c.ImGuiCol_Text, theme.accent);
            defer if (active) c.ImGui_PopStyleColor();
            if (c.ImGui_Button(@field(words.filters, @tagName(filter)))) screen.filter = filter;
            c.ImGui_SameLine();
        }
        c.ImGui_SetNextItemWidth(@max(gui.px(80), c.ImGui_GetContentRegionAvail().x));
        _ = c.ImGui_InputTextWithHint("##search", words.search, &screen.search, screen.search.len, c.ImGuiInputTextFlags_EscapeClearsAll);
    }

    fn drawRows(screen: *const Mods, view: *View, list: *const ModList) void {
        const search = std.mem.trim(u8, std.mem.sliceTo(&screen.search, 0), " ");
        // An arrow goes past the rows that are seen, so that each press shows.
        const shown = gui.frameArena().alloc(usize, list.items.len) catch @panic("out of memory");
        var count: usize = 0;
        for (list.items, 0..) |item, at| {
            if (item.mod == null or item.beyond or !screen.shows(list, item, search)) continue;
            shown[count] = at;
            count += 1;
        }
        for (shown[0..count], 0..) |at, place| {
            const item = list.items[at];
            const mod = list.modOf(item);
            const status = list.statuses[at];
            const above = nearest(list, shown[0..place], .last);
            const below = nearest(list, shown[place + 1 .. count], .first);
            const event = mod_row.draw(.{
                .id = item.name,
                .name = mod.title(list.description),
                .detail = if (status.isProblem()) reasonOf(view.launcher, status) else detailOf(list, at),
                .alert = status.isProblem(),
                .on = item.isOn() or !item.canBeListed(),
                .selected = list.chosen != null and std.mem.eql(u8, list.chosen.?, item.name),
                .can_change = item.canChange(),
                .can_rise = above != null,
                .can_sink = below != null,
            }) orelse continue;
            view.mods = switch (event) {
                .pick => .{ .choose = item.name },
                .toggle => .{ .toggle = item.name },
                .rise => .{ .move = .{ .name = item.name, .to = above.? } },
                .sink => .{ .move = .{ .name = item.name, .to = below.? } },
                .drop => |name| .{ .move = .{ .name = name, .to = item.name } },
            };
        }
        if (count == 0) widgets.text(words.no_match);
        const beyond = list.beyond();
        if (beyond > 0) {
            c.ImGui_PushTextWrapPos(0);
            defer c.ImGui_PopTextWrapPos();
            widgets.note(gui.fill(words.beyond, .{
                .most = gui.print("{d}", .{list.description.most_listed}),
                .count = gui.print("{d}", .{beyond}),
            }));
        }
    }

    /// The name of the first or the last mod of `places` that can move.
    fn nearest(list: *const ModList, places: []const usize, end: enum { first, last }) ?[]const u8 {
        for (0..places.len) |index| {
            const item = list.items[places[if (end == .first) index else places.len - 1 - index]];
            if (item.canChange()) return item.name;
        }
        return null;
    }

    fn shows(screen: *const Mods, list: *const ModList, item: Item, search: []const u8) bool {
        const on = item.isOn() or !item.canBeListed();
        switch (screen.filter) {
            .all => {},
            .on => if (!on) return false,
            .off => if (on) return false,
        }
        const title = list.modOf(item).title(list.description);
        return std.ascii.findIgnoreCase(title, search) != null or std.ascii.findIgnoreCase(item.name, search) != null;
    }
};

const Said = struct { words: []const u8, problem: bool = false };

/// What the player should know before the list: what went wrong, or why nothing can be applied.
fn situation(launcher: *const Launcher) ?Said {
    if (launcher.notice) |notice| return .{ .words = notice.text, .problem = true };
    const installation = launcher.installation() orelse return .{ .words = gui.fill(strings.home.no_game, .{ .game = launcher.game.name }) };
    if (launcher.gameRuns()) return .{ .words = gui.fill(words.playing, .{ .game = launcher.game.name }) };
    if (home.busy(launcher)) |busy| return .{ .words = busy };
    const state = launcher.state() orelse return .{ .words = strings.home.checking };
    if (!state.allows(.change_mods)) return .{ .words = state.words(gui.frameArena(), installation, launcher.engine()) catch @panic("out of memory") };
    if (launcher.game_settings) |file| if (file.unread) |err| {
        const problem: Problem = .{ .game_settings_unread = .{ .file = file.name, .err = err } };
        return .{ .words = problem.words(gui.frameArena(), launcher.game) catch @panic("out of memory"), .problem = true };
    };
    const list = launcher.mods() orelse return null;
    if (list.unread) |err| return .{ .words = gui.fill(words.unread, .{ .reason = strings.modReason(err) }), .problem = true };
    if (!list.isRead()) return .{ .words = words.reading };
    return null;
}

fn detailOf(list: *const ModList, at: usize) []const u8 {
    const mod = list.modOf(list.items[at]);
    const about = mod.manifest;
    const version = if (about.version) |version| gui.fill(strings.common.version, .{ .version = version }) else null;
    if (version != null and about.author != null) return gui.print("{s}, {s}", .{ version.?, about.author.? });
    return version orelse about.author orelse mod.name;
}

/// Why a mod won't load.
fn reasonOf(launcher: *const Launcher, status: Status) []const u8 {
    const engine = launcher.game.engine.name;
    return switch (status) {
        .loads, .off => "",
        .unreadable => |err| gui.fill(words.unreadable, .{ .reason = strings.modReason(err) }),
        .engine_too_old => |version| gui.fill(words.engine_too_old, .{ .engine = engine, .version = gui.print("{f}", .{version}) }),
        .damaged => |checksum| switch (checksum) {
            .differs, .none, .unchecked, .matches => words.damaged,
            .unreadable => |err| gui.fill(words.checksum_unread, .{ .reason = strings.modReason(err) }),
            .malformed => words.checksum_malformed,
            .for_another => words.checksum_for_another,
        },
        .checksum_gone => words.checksum_gone,
        .needs => |needs| gui.fill(switch (needs.why) {
            .missing => words.needs_missing,
            .off => words.needs_off,
            .after => words.needs_after,
            .failed => words.needs_failed,
        }, .{ .name = needs.name }),
    };
}

fn drawDetails(view: *const View, list: *const ModList, at: usize) void {
    const item = list.items[at];
    const mod = list.modOf(item);
    const about = mod.manifest;
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    if (view.picture) |picture| {
        const room = c.ImGui_GetContentRegionAvail().x;
        const width: f32 = @floatFromInt(picture.width);
        const height: f32 = @floatFromInt(picture.height);
        const scale = @min(room / width, gui.px(picture_height) / height);
        c.ImGui_Image(.{ ._TexData = null, ._TexID = picture.texture }, .{ .x = @max(1, width * scale), .y = @max(1, height * scale) });
    }
    widgets.heading(mod.title(list.description));
    if (about.version) |version| widgets.note(gui.fill(strings.common.version, .{ .version = version }));
    if (about.author) |author| widgets.note(gui.fill(words.author, .{ .author = author }));
    widgets.note(mod.name);
    const status = list.statuses[at];
    if (status.isProblem()) widgets.problem(reasonOf(view.launcher, status));
    if (list.twin(at)) |twin| widgets.problem(gui.fill(words.twin, .{ .name = twin.name }));
    if (!item.canBeListed()) widgets.problem(words.unlistable);
    if (mod.manifest_unread) |err| widgets.problem(gui.fill(words.manifest_unread, .{ .file = list.description.manifest, .reason = strings.modReason(err) }));
    if (mod.checksum == .unchecked) widgets.note(words.checking);
    if (about.description) |description| widgets.text(description);
    for ([_][]const usize{ list.conflicts.replaces, list.conflicts.replaced_by }, [_][]const u8{ words.replaces, words.replaced_by }) |places, title| {
        if (places.len == 0) continue;
        widgets.note(title);
        for (places) |place| widgets.label(theme.text, list.modOf(list.items[place]).title(list.description));
    }
}
