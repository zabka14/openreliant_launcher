//! The list of installations: the folders that hold a game, which the launcher keeps in its
//! settings. The launcher shows one of them, the selected one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Game = @import("game.zig").Game;
const paths = @import("paths.zig");
const settings_file = @import("settings.zig");
const Settings = settings_file.Settings;
const stand_in = @import("stand_in.zig");
const testing = std.testing;

pub const Installation = struct {
    /// What the settings call it.
    id: []const u8,
    game: *const Game,
    /// The folder that holds the game's files.
    folder: []const u8,
    /// Its name, as the player reads it.
    name: []const u8,
    /// Whether the launcher made the folder. It never deletes one it didn't make.
    made: bool,
    /// The id of the engine that plays it (`engines.Installed.id`), which may be gone. Null while
    /// none was chosen for it.
    engine: ?[]const u8,
};

/// Every installation. Each is a section of the settings, `[Installation <id>]`. The changes made
/// here are kept once the settings are saved.
pub const Library = struct {
    memory: std.heap.ArenaAllocator,
    settings: *Settings,
    items: std.ArrayList(Installation) = .empty,
    selected: ?usize = null,

    const section_kind = "Installation";
    const key = struct {
        const game = "Game";
        const folder = "Folder";
        const name = "Name";
        const made = "Made";
        const engine = "Engine";
    };
    /// In the launcher's own section.
    const selected_key = "Installation";
    const yes = "yes";
    const no = "no";

    /// Reads the list from `settings`, which must outlive it. An entry this version doesn't
    /// understand, such as one of a game that isn't in `games`, stays in the settings and out of the
    /// list.
    pub fn load(gpa: Allocator, settings: *Settings, games: []const *const Game) Allocator.Error!Library {
        var library: Library = .{ .memory = .init(gpa), .settings = settings };
        errdefer library.deinit();
        var ids = settings.list(section_kind);
        while (ids.next()) |id| {
            if (library.indexOf(id) != null) continue;
            if (try library.read(id, games)) |installation| try library.items.append(library.memory.allocator(), installation);
        }
        if (settings.file.get(settings_file.own_section, selected_key)) |id| library.selected = library.indexOf(id);
        if (library.selected == null and library.items.items.len > 0) library.selected = 0;
        return library;
    }

    pub fn deinit(library: *Library) void {
        library.memory.deinit();
        library.* = undefined;
    }

    fn read(library: *Library, id: []const u8, games: []const *const Game) Allocator.Error!?Installation {
        const arena = library.memory.allocator();
        const file = &library.settings.file;
        const section = try Settings.sectionOf(arena, section_kind, id);
        const game_id = file.get(section, key.game) orelse return null;
        const game = for (games) |game| {
            if (std.mem.eql(u8, game.id, game_id)) break game;
        } else return null;
        const folder = file.get(section, key.folder) orelse return null;
        return .{
            .id = try arena.dupe(u8, id),
            .game = game,
            .folder = try arena.dupe(u8, folder),
            .name = try arena.dupe(u8, file.get(section, key.name) orelse game.name),
            .made = std.ascii.eqlIgnoreCase(file.get(section, key.made) orelse no, yes),
            .engine = if (file.get(section, key.engine)) |engine| try arena.dupe(u8, engine) else null,
        };
    }

    fn indexOf(library: *const Library, id: []const u8) ?usize {
        for (library.items.items, 0..) |installation, index| {
            if (std.ascii.eqlIgnoreCase(installation.id, id)) return index;
        }
        return null;
    }

    /// The installation the launcher shows.
    pub fn current(library: *const Library) ?Installation {
        return library.items.items[library.selected orelse return null];
    }

    pub const New = struct {
        game: *const Game,
        folder: []const u8,
        made: bool,
        engine: ?[]const u8,
    };

    /// Adds an installation and selects it. When its folder is already in the list, the
    /// installation that is there is selected as it is.
    pub fn add(library: *Library, new: New) !void {
        const arena = library.memory.allocator();
        const file = &library.settings.file;
        for (library.items.items, 0..) |installation, index| {
            if (installation.game != new.game) continue;
            if (try paths.same(library.memory.child_allocator, installation.folder, new.folder)) return library.select(index);
        }
        const id = try library.settings.newId(arena, section_kind, new.game.id);
        const section = try Settings.sectionOf(arena, section_kind, id);
        // The folder first: a path the file can't hold then leaves nothing behind.
        try file.set(section, key.folder, new.folder);
        try file.set(section, key.game, new.game.id);
        try file.set(section, key.name, new.game.name);
        try file.set(section, key.made, if (new.made) yes else no);
        if (new.engine) |engine| try file.set(section, key.engine, engine);
        try library.items.append(arena, .{
            .id = id,
            .game = new.game,
            .folder = try arena.dupe(u8, new.folder),
            .name = new.game.name,
            .made = new.made,
            .engine = if (new.engine) |engine| try arena.dupe(u8, engine) else null,
        });
        try library.select(library.items.items.len - 1);
    }

    fn select(library: *Library, index: usize) !void {
        try library.settings.file.set(settings_file.own_section, selected_key, library.items.items[index].id);
        library.selected = index;
    }

    /// Gives the selected installation the engine `id`, where there is one.
    pub fn setEngine(library: *Library, id: []const u8) !void {
        const installation = &library.items.items[library.selected orelse return];
        const arena = library.memory.allocator();
        const section = try Settings.sectionOf(arena, section_kind, installation.id);
        try library.settings.file.set(section, key.engine, id);
        installation.engine = try arena.dupe(u8, id);
    }
};

const test_games = [_]*const Game{&stand_in.game};

fn newInstallation(folder: []const u8) Library.New {
    return .{ .game = &stand_in.game, .folder = folder, .made = false, .engine = null };
}

test "the installations are found again in the settings" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    {
        var library: Library = try .load(testing.allocator, &settings, &test_games);
        defer library.deinit();
        try testing.expectEqual(null, library.current());
        try library.add(.{ .game = &stand_in.game, .folder = "/games/one", .made = true, .engine = "engine-1" });
        try library.add(newInstallation("/games/two"));
    }
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try testing.expectEqual(2, library.items.items.len);
    try testing.expectEqualDeep(Installation{
        .id = "stand-in-1",
        .game = &stand_in.game,
        .folder = "/games/one",
        .name = "Stand-in Game",
        .made = true,
        .engine = "engine-1",
    }, library.items.items[0]);
    // The last one added is the one the launcher shows.
    const current = library.current().?;
    try testing.expectEqualStrings("stand-in-2", current.id);
    try testing.expect(!current.made);
    try testing.expectEqual(null, current.engine);
}

test "a folder that is already in the list is selected, not added again" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try library.add(newInstallation("/games/one"));
    try library.add(newInstallation("/games/two"));
    try library.add(newInstallation("/games/one/"));
    try testing.expectEqual(2, library.items.items.len);
    try testing.expectEqualStrings("stand-in-1", library.current().?.id);
    try testing.expectEqualStrings("stand-in-1", settings.file.get("Launcher", "Installation").?);
}

test "the engine is given to the selected installation alone" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try library.setEngine("engine-1");
    try library.add(newInstallation("/games/one"));
    try library.add(newInstallation("/games/two"));
    try library.setEngine("engine-2");
    try testing.expectEqual(null, library.items.items[0].engine);
    try testing.expectEqualStrings("engine-2", library.current().?.engine.?);
    try testing.expectEqualStrings("engine-2", settings.file.get("Installation stand-in-2", "Engine").?);
}

test "an installation of a game this version doesn't know stays in the settings" {
    const text = "[Launcher]\nInstallation=other-1\n\n[Installation other-1]\nGame=other\nFolder=/other\n\n[Installation stand-in-1]\nGame=stand-in\nFolder=/games/one\n";
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    settings.file.deinit();
    settings.file = try .parse(testing.allocator, text);
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try testing.expectEqual(1, library.items.items.len);
    // What is left out of an entry has its default: the launcher never deletes a folder on a guess.
    try testing.expectEqualStrings("Stand-in Game", library.current().?.name);
    try testing.expect(!library.current().?.made);
    try testing.expectEqualStrings(text, settings.file.text());
}

test "a folder the settings can't hold is refused, and nothing is added" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try testing.expectError(error.Unwritable, library.add(newInstallation("/two\nlines")));
    try testing.expectEqual(null, library.current());
    try testing.expectEqualStrings("", settings.file.text());
}
