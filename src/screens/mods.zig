//! The mods of the installation shown: which are on, the order they load in, and what is wrong with
//! the ones that won't load. What the player changes waits until they apply it.

const std = @import("std");
const Io = std.Io;
const c = @import("c");

const isPage = @import("../core/catalogue.zig").isPage;
const drawUnread = @import("catalogue.zig").drawUnread;
const versionAndAuthor = @import("catalogue.zig").versionAndAuthor;
const Launcher = @import("../core/launcher.zig").Launcher;
const mod_change = @import("../core/mod_change.zig");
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
const busy = @import("busy.zig");
const home = @import("home.zig");
const mod_questions = @import("mod_questions.zig");
const view_file = @import("view.zig");
const View = view_file.View;

const list_share = 0.58;
const column_gap = 20;
const picture_height = 150;
const filter_width = 200;

pub const Mods = struct {
    filter: Filter = .all,
    /// What the player looks for, with a NUL after it.
    search: [128]u8 = @splat(0),
    /// The mod that the player is asked to confirm the removal of, and whether what it saved goes too.
    removing: ?Name = null,
    /// The mod that was picked at the last frame.
    shown: ?Name = null,
    saved: bool = false,

    /// The list is read again while the question is there.
    const Name = struct {
        buffer: [Io.Dir.max_name_bytes]u8,
        length: usize,

        fn of(name: []const u8) Name {
            var kept: Name = .{ .buffer = undefined, .length = name.len };
            @memcpy(kept.buffer[0..name.len], name);
            return kept;
        }
    };

    const Filter = enum { all, on, off, updates };

    pub fn draw(screen: *Mods, view: *View) void {
        screen.drawPage(view);
        const list = view.launcher.mods() orelse return;
        const name = if (screen.removing) |*kept| kept.buffer[0..kept.length] else null;
        const answer = mod_questions.removal(view, list, name, &screen.saved) orelse return;
        if (answer == .confirm) view.mods = .{ .remove = .{ .name = gui.frameArena().dupe(u8, name.?) catch @panic("out of memory"), .saved = screen.saved } };
        screen.removing = null;
    }

    fn drawPage(screen: *Mods, view: *View) void {
        const launcher = view.launcher;
        const list = launcher.mods();
        // Opened without the home screen, such as from the command line.
        if (list == null and launcher.installation() != null and launcher.game.mods != null) view.mods = .read;
        // Anywhere on the screen.
        if (view.drop != null and launcher.canChangeMods()) view.mods = .add_dropped;
        const said = situation(launcher);
        var slots: layout.Slots = .initMany(&.{ .title, .content, .buttons });
        // The updates of its mods aren't offered.
        const failed = if (launcher.catalogue.found()) |found| found.failed else &.{};
        if (said != null or failed.len > 0) slots.insert(.text);
        const adding = isAdding(launcher);
        if (adding) slots.insert(.progress);
        const page: Page = .begin(slots);
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(words.title);
        }
        if (slots.contains(.text)) {
            page.open(.text);
            defer page.close();
            if (said) |what| if (what.problem) widgets.problem(what.words) else widgets.text(what.words);
            drawUnread(failed);
        }
        {
            page.open(.content);
            defer page.close();
            if (list) |known| if (known.isRead()) screen.drawContent(view, known);
        }
        if (adding) {
            page.open(.progress);
            defer page.close();
            drawProgress(launcher);
        }
        {
            page.open(.buttons);
            defer page.close();
            // What runs is over before anything is applied.
            if (busy.drawCancel(view)) {
                if (widgets.button(strings.common.back, .{})) view.go = .home;
                return;
            }
            const changed = if (list) |known| known.hasChanges() else false;
            if (widgets.button(words.apply, .{ .kind = .main, .enabled = changed and launcher.canSetGame() and launcher.canApply(list.?) })) view.mods = .apply;
            if (widgets.button(words.cancel, .{ .enabled = changed })) view.mods = .cancel;
            if (widgets.button(words.refresh, .{ .enabled = list != null and list.?.reading == null })) view.mods = .read;
            if (launcher.catalogue.exists()) {
                if (widgets.button(strings.catalogue.open, .{})) view.go = .catalogue;
            } else if (launcher.repositoriesDescription() != null) {
                // The way back to the catalogue, which an empty list hides.
                if (widgets.button(strings.repositories.open, .{})) view.go = .repositories;
            }
            if (widgets.button(strings.common.back, .{})) view.go = .home;
        }
    }

    fn drawContent(screen: *Mods, view: *View, list: *const ModList) void {
        const launcher = view.launcher;
        if (list.listing.mods.len == 0) {
            drawAdd(view);
            if (list.unread == null) widgets.text(gui.fill(words.none, .{ .folder = list.description.folder }));
            return;
        }
        const room = c.ImGui_GetContentRegionAvail();
        const list_width = @round(room.x * list_share);
        _ = c.ImGui_BeginChild("##left", .{ .x = list_width, .y = room.y }, c.ImGuiChildFlags_NavFlattened, 0);
        drawAdd(view);
        screen.drawFilter();
        _ = c.ImGui_BeginChild("##rows", .{ .x = 0, .y = 0 }, c.ImGuiChildFlags_NavFlattened, 0);
        screen.drawRows(view, list);
        mod_row.scrollToDragged();
        c.ImGui_EndChild();
        c.ImGui_EndChild();
        c.ImGui_SameLineEx(0, gui.px(column_gap));
        _ = c.ImGui_BeginChild("##details", .{ .x = 0, .y = room.y }, c.ImGuiChildFlags_NavFlattened, 0);
        if (list.chosenPlace()) |at| {
            drawDetails(view, list, at);
            const mod = list.modOf(list.items[at]);
            if (launcher.updateOf(mod)) |entry| {
                const update = gui.fill(strings.update.install, .{ .version = entry.version.? });
                c.ImGui_BeginDisabled(!launcher.canGetMod());
                defer c.ImGui_EndDisabled();
                if (widgets.smallButton(update)) view.catalogue = .{ .install = entry.id };
            }
            if (mod.manifest.url) |page| if (isPage(page)) {
                if (widgets.smallButton(strings.catalogue.page)) view.open = .{ .page = page };
            };
            screen.drawRemove(view, list.items[at].name);
        }
        c.ImGui_EndChild();
    }

    /// The two ways to choose a mod: the system's dialog shows files or folders, not both.
    fn drawAdd(view: *View) void {
        const launcher = view.launcher;
        const description = launcher.installation().?.game.mods.?;
        c.ImGui_BeginDisabled(!launcher.canChangeMods());
        defer c.ImGui_EndDisabled();
        if (widgets.smallButton(words.add)) view.pick = .{
            .what = .mod,
            .kind = .file,
            .filters = gui.frameArena().dupe(view_file.Pick.Filter, &.{
                .{ .name = words.files, .pattern = gui.print("{s};{s}", .{ std.mem.trimStart(u8, description.archive_extension, "."), mod_change.zip_pattern }) },
                .{ .name = strings.files.all, .pattern = "*" },
            }) catch @panic("out of memory"),
        };
        c.ImGui_SameLine();
        if (widgets.smallButton(words.add_folder)) view.pick = .{ .what = .mod, .kind = .folder };
        const count = launcher.countUpdates();
        if (count == 0) return;
        c.ImGui_SameLine();
        if (widgets.smallButton(gui.fill(strings.catalogue.update_all, .{ .count = gui.print("{d}", .{count}) }))) view.catalogue = .update_all;
    }

    fn drawRemove(screen: *Mods, view: *View, name: []const u8) void {
        c.ImGui_Dummy(.{ .x = 0, .y = gui.px(8) });
        c.ImGui_BeginDisabled(!view.launcher.canChangeMods());
        defer c.ImGui_EndDisabled();
        if (!widgets.smallButton(words.remove)) return;
        screen.removing = .of(name);
        screen.saved = false;
    }

    fn drawFilter(screen: *Mods) void {
        inline for (comptime std.enums.values(Filter)) |filter| {
            const active = screen.filter == filter;
            if (active) c.ImGui_PushStyleColor(c.ImGuiCol_Text, theme.accent);
            defer if (active) c.ImGui_PopStyleColor();
            if (widgets.smallButton(@field(words.filters, @tagName(filter)))) screen.filter = filter;
            c.ImGui_SameLine();
        }
        c.ImGui_SetNextItemWidth(@max(gui.px(widgets.least_field), c.ImGui_GetContentRegionAvail().x));
        _ = c.ImGui_InputTextWithHint("##search", words.search, &screen.search, screen.search.len, c.ImGuiInputTextFlags_EscapeClearsAll);
    }

    fn drawRows(screen: *Mods, view: *View, list: *const ModList) void {
        const search = std.mem.trim(u8, std.mem.sliceTo(&screen.search, 0), " ");
        // An arrow goes past the rows that are seen, so that each press shows.
        const shown = gui.frameArena().alloc(usize, list.items.len) catch @panic("out of memory");
        var count: usize = 0;
        for (list.items, 0..) |item, at| {
            if (item.mod == null or item.beyond or !screen.shows(view.launcher, list, item, search)) continue;
            shown[count] = at;
            count += 1;
        }
        const before = if (screen.shown) |*kept| kept.buffer[0..kept.length] else "";
        const changed = list.chosen != null and !std.mem.eql(u8, list.chosen.?, before);
        for (shown[0..count], 0..) |at, place| {
            const item = list.items[at];
            const mod = list.modOf(item);
            const status = list.statuses[at];
            const above = nearest(list, shown[0..place], .last);
            const below = nearest(list, shown[place + 1 .. count], .first);
            const selected = list.chosen != null and std.mem.eql(u8, list.chosen.?, item.name);
            const event = mod_row.draw(.{
                .id = item.name,
                .name = mod.title(list.description),
                .detail = if (status.isProblem()) reasonOf(view.launcher, status) else detailOf(view.launcher, list, at),
                .alert = status.isProblem(),
                .on = item.isOn() or !item.canBeListed(),
                .selected = selected,
                .can_change = item.canChange(),
                .can_rise = above != null,
                .can_sink = below != null,
            });
            if (selected and changed) {
                // One that was just added may be out of sight.
                if (!c.ImGui_IsItemVisible()) c.ImGui_SetScrollHereY(1);
                screen.shown = .of(item.name);
            }
            const done = event orelse continue;
            view.mods = switch (done) {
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

    fn shows(screen: *const Mods, launcher: *const Launcher, list: *const ModList, item: Item, search: []const u8) bool {
        const on = item.isOn() or !item.canBeListed();
        switch (screen.filter) {
            .all => {},
            .on => if (!on) return false,
            .off => if (on) return false,
            .updates => if (launcher.updateOf(list.modOf(item)) == null) return false,
        }
        const title = list.modOf(item).title(list.description);
        return std.ascii.findIgnoreCase(title, search) != null or std.ascii.findIgnoreCase(item.name, search) != null;
    }
};

/// Whether a mod is on its way in, which has a progress and can be stopped.
pub fn isAdding(launcher: *const Launcher) bool {
    return if (launcher.changing_mods) |changing| changing.what.canStop() else false;
}

/// How far the mod is that is on its way in.
pub fn drawProgress(launcher: *const Launcher) void {
    const copied = launcher.changing_mods.?.progress orelse mod_change.Progress{ .done = 0, .total = 0 };
    const total: f32 = @floatFromInt(@max(1, copied.total));
    widgets.progress(@as(f32, @floatFromInt(copied.done)) / total, if (copied.total == 0) "" else gui.fill(words.progress, .{
        .done = gui.smallSize(copied.done),
        .total = gui.smallSize(copied.total),
    }));
}

pub const Said = struct { words: []const u8, problem: bool = false };

/// What the player should know before the list: what went wrong, or why nothing can be applied.
pub fn situation(launcher: *const Launcher) ?Said {
    if (launcher.notice) |notice| return .{ .words = notice.text, .problem = true };
    const installation = launcher.installation() orelse return .{ .words = gui.fill(strings.home.no_game, .{ .game = launcher.game.name }) };
    if (launcher.gameRuns()) return .{ .words = gui.fill(words.playing, .{ .game = launcher.game.name }) };
    if (busy.words(launcher)) |what| return .{ .words = what };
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

fn detailOf(launcher: *const Launcher, list: *const ModList, at: usize) []const u8 {
    const mod = list.modOf(list.items[at]);
    if (launcher.updateOf(mod)) |entry| return gui.fill(words.update_available, .{ .version = mod.manifest.version.?, .newer = entry.version.? });
    const about = mod.manifest;
    return versionAndAuthor(about.version, about.author) orelse mod.name;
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
