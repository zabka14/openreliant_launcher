//! The mods that the repositories offer: what each is, installing one, and updating those that are
//! there.

const std = @import("std");
const c = @import("c");

const catalogues = @import("../core/catalogue.zig");
const Entry = catalogues.Entry;
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const words = strings.catalogue;
const catalogue_row = @import("../ui/catalogue_row.zig");
const gui = @import("../ui/gui.zig");
const layout = @import("../ui/layout.zig");
const Page = @import("../ui/page.zig").Page;
const theme = @import("../ui/theme.zig");
const widgets = @import("../ui/widgets.zig");
const busy = @import("busy.zig");
const home = @import("home.zig");
const mods = @import("mods.zig");
const progress = @import("progress.zig");
const View = @import("view.zig").View;

const list_share = 0.55;
const column_gap = 20;
const picture_height = 110;

pub const Catalogue = struct {
    /// What the player looks for, with a NUL after it.
    search: [128]u8 = @splat(0),
    updates_only: bool = false,

    pub fn draw(screen: *Catalogue, view: *View) void {
        const launcher = view.launcher;
        const own = &launcher.catalogue;
        // Opened without another screen, such as from the command line.
        if (launcher.mods() == null and launcher.installation() != null) view.mods = .read;
        if (own.isNew() and !own.isReading()) view.catalogue = .open;
        var slots: layout.Slots = .initMany(&.{ .title, .content, .buttons });
        const said = situation(launcher);
        const failed = if (own.found()) |found| found.failed else &.{};
        if (said != null or failed.len > 0) slots.insert(.text);
        const getting_mod = mods.isAdding(launcher);
        if (getting_mod or launcher.getting != null) slots.insert(.progress);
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
            if (own.found()) |found| screen.drawContent(view, found);
        }
        if (slots.contains(.progress)) {
            page.open(.progress);
            defer page.close();
            if (getting_mod) mods.drawProgress(launcher) else progress.drawDownload(launcher.game.engine.name, launcher.getting.?);
        }
        page.open(.buttons);
        defer page.close();
        if (!busy.drawCancel(view)) {
            const count = launcher.countUpdates();
            const update_all = gui.fill(words.update_all, .{ .count = gui.print("{d}", .{count}) });
            if (count > 0) if (widgets.button(update_all, .{ .kind = .main, .enabled = launcher.canGetMod() })) {
                view.catalogue = .update_all;
            };
            if (own.isReading()) {
                if (widgets.button(strings.common.cancel, .{})) view.catalogue = .stop;
            } else if (widgets.button(words.refresh, .{ .enabled = own.exists() and launcher.network != null })) view.catalogue = .read;
            if (widgets.button(strings.repositories.open, .{})) view.go = .repositories;
            if (widgets.button(strings.mods.title, .{})) view.go = .mods;
        }
        if (widgets.button(strings.common.back, .{})) view.go = .home;
    }

    fn drawContent(screen: *Catalogue, view: *View, found: *const catalogues.Catalogue) void {
        if (found.entries.len == 0) {
            if (found.failed.len == 0 and found.pending.len == 0) widgets.text(words.none);
            return;
        }
        const room = c.ImGui_GetContentRegionAvail();
        _ = c.ImGui_BeginChild("##left", .{ .x = @round(room.x * list_share), .y = room.y }, c.ImGuiChildFlags_NavFlattened, 0);
        screen.drawFilter();
        _ = c.ImGui_BeginChild("##rows", .{ .x = 0, .y = 0 }, c.ImGuiChildFlags_NavFlattened, 0);
        screen.drawRows(view, found);
        c.ImGui_EndChild();
        c.ImGui_EndChild();
        c.ImGui_SameLineEx(0, gui.px(column_gap));
        _ = c.ImGui_BeginChild("##details", .{ .x = 0, .y = room.y }, c.ImGuiChildFlags_NavFlattened, 0);
        if (view.launcher.catalogue.chosenPlace()) |at| drawDetails(view, &found.entries[at], at);
        c.ImGui_EndChild();
    }

    fn drawFilter(screen: *Catalogue) void {
        for ([_]bool{ false, true }, [_][]const u8{ words.all, words.updates }) |only, name| {
            const active = screen.updates_only == only;
            if (active) c.ImGui_PushStyleColor(c.ImGuiCol_Text, theme.accent);
            defer if (active) c.ImGui_PopStyleColor();
            if (widgets.smallButton(name)) screen.updates_only = only;
            c.ImGui_SameLine();
        }
        c.ImGui_SetNextItemWidth(@max(gui.px(widgets.least_field), c.ImGui_GetContentRegionAvail().x));
        _ = c.ImGui_InputTextWithHint("##search", words.search, &screen.search, screen.search.len, c.ImGuiInputTextFlags_EscapeClearsAll);
    }

    fn drawRows(screen: *const Catalogue, view: *View, found: *const catalogues.Catalogue) void {
        const launcher = view.launcher;
        const search = std.mem.trim(u8, std.mem.sliceTo(&screen.search, 0), " ");
        const chosen = launcher.catalogue.chosenPlace();
        var group: ?[]const u8 = null;
        var any = false;
        for (found.entries, 0..) |*entry, at| {
            if (!matches(entry, search)) continue;
            // Working it out for each mod on the screen alone keeps a long list quick.
            if (screen.updates_only and !isUpdate(launcher.actionOf(entry))) continue;
            const own = entry.group() orelse words.other;
            if (!any or !std.ascii.eqlIgnoreCase(own, group.?)) {
                if (any) widgets.gap();
                widgets.heading(titled(own));
            }
            group = own;
            any = true;
            const action = launcher.actionOf(entry);
            const row = catalogue_row.draw(.{
                .id = entry.id,
                .picture = pictureOf(view, at),
                .name = entry.title(),
                .detail = detailOf(entry),
                .state = if (action) |known| stateOf(launcher, known) else "",
                .tone = if (action) |known| switch (known) {
                    .update => .news,
                    .engine_too_old => .problem,
                    else => .quiet,
                } else .quiet,
                .selected = chosen == at,
            });
            if (row.pressed) view.catalogue = .{ .choose = entry.id };
            if (row.seen) view.pictured.append(gui.frameArena(), at) catch @panic("out of memory");
        }
        if (!any) widgets.text(if (screen.updates_only and search.len == 0) words.up_to_date else strings.mods.no_match);
    }

    fn matches(entry: *const Entry, search: []const u8) bool {
        for ([_]?[]const u8{ entry.name, entry.id, entry.author, entry.category }) |text| {
            if (text) |given| if (std.ascii.findIgnoreCase(given, search) != null) return true;
        }
        return false;
    }

    fn isUpdate(action: ?catalogues.Action) bool {
        return if (action) |known| known == .update else false;
    }
};

/// What the player should know before the list.
fn situation(launcher: *const Launcher) ?mods.Said {
    if (mods.situation(launcher)) |said| return said;
    const own = &launcher.catalogue;
    if (own.reading) |reading| return .{ .words = gui.fill(words.reading, .{ .names = named(reading.pending) }) };
    if (!own.exists()) return .{ .words = words.no_repository };
    // The player stopped it.
    if (own.found()) |found| if (found.pending.len > 0) return .{ .words = gui.fill(words.not_read, .{ .names = named(found.pending) }) };
    return null;
}

fn named(repositories: []const catalogues.Repository) []const u8 {
    const names = gui.frameArena().alloc([]const u8, repositories.len) catch @panic("out of memory");
    for (names, repositories) |*name, repository| name.* = repository.name;
    return std.mem.join(gui.frameArena(), ", ", names) catch @panic("out of memory");
}

/// Says which repositories can't be read, and why.
pub fn drawUnread(failed: []const catalogues.Catalogue.Failure) void {
    for (failed) |failure| widgets.problem(gui.fill(words.unread, .{ .name = failure.repository.name, .reason = strings.repositoryReason(failure.err) }));
}

fn pictureOf(view: *const View, at: usize) ?catalogue_row.Picture {
    for (view.thumbnails) |thumbnail| if (thumbnail.place == at) return thumbnail.picture;
    return null;
}

/// A folder of a category, such as `capital-ships`, as a title.
fn titled(name: []const u8) []const u8 {
    const title = gui.frameArena().dupe(u8, name) catch @panic("out of memory");
    if (title.len > 0) title[0] = std.ascii.toUpper(title[0]);
    for (title) |*byte| if (byte.* == '-') {
        byte.* = ' ';
    };
    return title;
}

fn detailOf(entry: *const Entry) []const u8 {
    return versionAndAuthor(entry.version, entry.author) orelse entry.id;
}

/// The words for the version and the author of a mod, or null when neither is known.
pub fn versionAndAuthor(version: ?[]const u8, author: ?[]const u8) ?[]const u8 {
    const numbered = gui.fill(strings.common.version, .{ .version = version orelse return author });
    return if (author) |name| gui.print("{s}, {s}", .{ numbered, name }) else numbered;
}

fn stateOf(launcher: *const Launcher, action: catalogues.Action) []const u8 {
    return switch (action) {
        .install => "",
        .install_again, .none, .by_hand, .repository_unread => words.installed,
        .update => words.update,
        .engine_too_old => gui.fill(words.engine_too_old, .{ .engine = launcher.game.engine.name }),
    };
}

fn drawDetails(view: *View, entry: *const Entry, at: usize) void {
    const launcher = view.launcher;
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    if (pictureOf(view, at)) |picture| {
        c.ImGui_Image(.{ ._TexData = null, ._TexID = picture.texture }, catalogue_row.fit(picture, c.ImGui_GetContentRegionAvail().x, gui.px(picture_height)));
    }
    widgets.heading(entry.title());
    const size = gui.fill(words.size, .{ .size = gui.smallSize(entry.size) });
    widgets.note(if (entry.version) |version| gui.print("{s}, {s}", .{ gui.fill(strings.common.version, .{ .version = version }), size }) else size);
    // Above the rest, where it needs no scrolling.
    if (launcher.actionOf(entry)) |action| drawAction(view, entry, action);
    if (entry.page) |page| {
        if (widgets.link(words.page, .{ .width = c.ImGui_GetContentRegionAvail().x })) view.open = .{ .page = page };
    }
    if (entry.author) |author| widgets.note(gui.fill(strings.mods.author, .{ .author = author }));
    if (entry.engine) |version| widgets.note(gui.fill(strings.mods.engine_too_old, .{ .engine = launcher.game.engine.name, .version = gui.print("{f}", .{version}) }));
    if (entry.category) |category| widgets.note(gui.fill(words.category, .{ .category = category }));
    if (launcher.catalogue.repositories.len > 1) widgets.note(gui.fill(words.repository, .{ .name = entry.repository }));
    widgets.gap();
    if (entry.description) |description| widgets.text(description);
}

/// What the player can do with the mod, or why nothing.
fn drawAction(view: *View, entry: *const Entry, action: catalogues.Action) void {
    const launcher = view.launcher;
    const button = switch (action) {
        .install => words.install,
        .install_again => words.install_again,
        .update => gui.fill(strings.update.install, .{ .version = entry.version orelse "" }),
        .none => return widgets.text(words.up_to_date_one),
        .by_hand => |folder| return widgets.text(gui.fill(words.by_hand, .{ .folder = folder })),
        .repository_unread => |name| return widgets.text(gui.fill(words.origin_unread, .{ .name = name })),
        .engine_too_old => |version| return drawRemedy(view, version),
    };
    if (widgets.button(button, .{ .kind = .main, .enabled = launcher.canGetMod() })) view.catalogue = .{ .install = entry.id };
    c.ImGui_NewLine();
}

/// What can be done about a mod that needs the version `needed` of the engine.
fn drawRemedy(view: *View, needed: @import("../core/engines.zig").Version) void {
    const launcher = view.launcher;
    const engine = launcher.game.engine.name;
    const own = launcher.engine().?;
    widgets.problem(gui.fill(words.needs_engine, .{
        .engine = engine,
        .version = gui.print("{f}", .{needed}),
        .current = gui.print("{f}", .{own.version}),
    }));
    // The download has its own line.
    if (launcher.getting != null) return;
    switch (launcher.remedyFor(needed)) {
        .update => {
            const button = gui.fill(words.update_engine, .{ .engine = engine, .version = gui.print("{f}", .{launcher.offer().?.release.version}) });
            if (widgets.button(button, .{ .enabled = launcher.canUpdate() })) view.update_engine = true;
        },
        .manage => {
            widgets.text(words.own_engine);
            if (widgets.button(gui.fill(strings.home.manage_engine, .{ .engine = engine }), .{ .enabled = launcher.canChangeEngines() })) view.manage_engine = true;
        },
        .follow => {
            widgets.text(words.stays);
            if (widgets.button(strings.pin.follow, .{ .enabled = launcher.canPick() })) view.manage_engine = true;
        },
        .look => {
            if (widgets.button(strings.versions.check, .{ .enabled = launcher.canLook() })) view.look_for_updates = true;
        },
        .wait => return widgets.text(gui.fill(words.no_engine_yet, .{ .engine = engine })),
    }
    c.ImGui_NewLine();
}

test titled {
    defer gui.newFrame();
    try std.testing.expectEqualStrings("Capital ships", titled("capital-ships"));
    try std.testing.expectEqualStrings("", titled(""));
}

fn testEntry(entry: struct { id: []const u8 = "", name: ?[]const u8 = null, version: ?[]const u8 = null, author: ?[]const u8 = null, category: ?[]const u8 = null }) Entry {
    return .{
        .id = entry.id,
        .name = entry.name,
        .version = entry.version,
        .author = entry.author,
        .category = entry.category,
        .archive = "",
        .size = 0,
        .digest = @splat(0),
        .repository = "",
        .reach = .stranger,
    };
}

test "a search looks in the name, the id, the author and the category, in any case" {
    const entry = testEntry(.{ .id = "viper", .name = "Red ships", .author = "Ann", .category = "ships/fighters" });
    for ([_][]const u8{ "", "RED", "vip", "ann", "fighters" }) |search| try std.testing.expect(Catalogue.matches(&entry, search));
    try std.testing.expect(!Catalogue.matches(&entry, "blue"));
    try std.testing.expect(!Catalogue.matches(&testEntry(.{}), "red"));
}

test detailOf {
    defer gui.newFrame();
    const expect = std.testing.expectEqualStrings;
    try expect("Version 1.2, Ann", detailOf(&testEntry(.{ .version = "1.2", .author = "Ann" })));
    try expect("Version 1.2", detailOf(&testEntry(.{ .version = "1.2" })));
    try expect("Ann", detailOf(&testEntry(.{ .author = "Ann" })));
    try expect("viper", detailOf(&testEntry(.{ .id = "viper" })));
}

test named {
    defer gui.newFrame();
    try std.testing.expectEqualStrings("one, two", named(&.{ .{ .name = "one", .url = "" }, .{ .name = "two", .url = "" } }));
}
