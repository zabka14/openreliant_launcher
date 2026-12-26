//! The list of installations: the folders that hold a game, which the launcher keeps in its
//! settings. The launcher shows one of them, the selected one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Condition = @import("condition.zig").Condition;
const disk = @import("disk.zig");
const Version = @import("engines.zig").Version;
const contract = @import("game.zig");
const Game = contract.Game;
const launch_options = @import("launch_options.zig");
const Options = @import("options.zig").Options;
const paths = @import("paths.zig");
const settings_file = @import("settings.zig");
const Settings = settings_file.Settings;
const stand_in = @import("stand_in.zig");
const testing = std.testing;
const Value = @import("field.zig").Value;

pub const Installation = struct {
    /// What the settings call it.
    id: []const u8,
    game: *const Game,
    /// The folder that holds the game's files.
    folder: []const u8,
    /// Its name, as the player reads it.
    name: []const u8,
    /// The release it was installed from, as the player reads it (`contract.Release`). Null when the launcher
    /// doesn't know, as for a game that the player added.
    release: ?[]const u8 = null,
    /// The folder that the launcher made for it, or null when it didn't make one or can't tell that one
    /// from another. It never deletes one it didn't make.
    made: ?disk.Origin,
    /// The id of the external engine that was chosen for it (`engines.Installed.id`), which may be
    /// gone. Null when it follows the version in use: `Launcher.engineOf` says which engine plays it.
    engine: ?[]const u8,
    /// The managed version that the player had it stay on, which may be gone. Null when it follows the
    /// version in use, or has an external engine.
    pinned: ?Version = null,
    /// Whether an install into the folder started and didn't end well. The settings keep it from
    /// before the install starts until it has succeeded, so that a launcher that stops in between
    /// leaves it.
    incomplete: bool = false,
    /// While it is incomplete, what that install was given: a path, or null, for each of the game's
    /// media. Empty when none was kept.
    discs: []const ?[]const u8 = &.{},
    /// The engine, with its version, that had copied each of them whole when it stopped, or null.
    whole: []const ?[]const u8 = &.{},
    /// What the folder was like when the launcher last looked, which the settings don't keep. Null
    /// until it has looked.
    condition: ?Condition = null,
    /// Which folder it was then: the player may have put another one at the same path.
    origin: ?disk.Origin = null,
    /// The media whose part the folder lacked then. The game can be played without them.
    missing: contract.MediaSet = .empty,
    /// What it is started with, for the options that aren't at their default. The settings keep those
    /// that last as long as the installation.
    options: []const launch_options.Chosen = &.{},

    /// Whether there is a whole game in the folder to copy.
    pub fn isWhole(installation: Installation) bool {
        const found = installation.condition orelse return false;
        return found != .absent and !installation.incomplete;
    }

    /// Whether the launcher may delete the folder, as far as the list tells: `delete.zig` looks at the
    /// folder itself. What an install or a delete that stopped left can be any part of the game.
    pub fn isDeletable(installation: Installation) bool {
        const made = installation.made orelse return false;
        if (!std.meta.eql(made, installation.origin orelse return false)) return false;
        return switch (installation.condition orelse return false) {
            .writable, .read_only => true,
            .absent => |found| installation.incomplete and found != .no_folder,
        };
    }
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
        const release = "Release";
        const made = "Made";
        /// With `made`: which folder that was.
        const origin = "MadeFolder";
        const engine = "Engine";
        const version = "Version";
        const incomplete = "Incomplete";
        /// Before the id of a launch option.
        const option = "Option ";
        /// With the number of a medium after it, from 1.
        const disc = "Disc";
        /// The same.
        const whole = "Whole";
        /// With the id of an advanced option of the install after it.
        const install_option = "Option-";
    };
    /// In the launcher's own section: the installation shown, and the one played last.
    const selected_key = "Installation";
    const played_key = "Played";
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
        // The one played last is the one the player wants again, whatever they looked at since.
        for ([_][]const u8{ played_key, selected_key }) |own| {
            if (library.selected == null) library.selected = library.indexOf(settings.file.get(settings_file.own_section, own) orelse continue);
        }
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
            .release = if (file.get(section, key.release)) |release| try arena.dupe(u8, release) else null,
            .made = if (std.ascii.eqlIgnoreCase(file.get(section, key.made) orelse no, yes)) disk.Origin.parse(file.get(section, key.origin) orelse "") else null,
            .engine = if (file.get(section, key.engine)) |engine| try arena.dupe(u8, engine) else null,
            .pinned = if (file.get(section, key.version)) |version| Version.parse(try arena.dupe(u8, version)) catch null else null,
            .incomplete = std.ascii.eqlIgnoreCase(file.get(section, key.incomplete) orelse no, yes),
            .options = try library.readOptions(section, game),
            .discs = try library.readMedia(section, key.disc, game.media.len),
            .whole = try library.readMedia(section, key.whole, game.media.len),
        };
    }

    /// The launch options that the settings keep in `section`. One that can't be used stays there.
    fn readOptions(library: *Library, section: []const u8, game: *const Game) Allocator.Error![]const launch_options.Chosen {
        const arena = library.memory.allocator();
        var chosen: []const launch_options.Chosen = &.{};
        for (game.launch_options) |option| {
            if (option.lasts != .installation) continue;
            const text = library.settings.file.get(section, try optionKey(arena, option)) orelse continue;
            chosen = try launch_options.with(arena, game.launch_options, chosen, option, option.read(text) orelse continue);
        }
        return chosen;
    }

    fn optionKey(arena: Allocator, option: *const launch_options.Option) Allocator.Error![]const u8 {
        return std.mem.concat(arena, u8, &.{ key.option, option.field.id });
    }

    /// The value of the key `name` for each of `count` media. Empty when none has one.
    fn readMedia(library: *Library, section: []const u8, name: []const u8, count: usize) Allocator.Error![]const ?[]const u8 {
        const arena = library.memory.allocator();
        const values = try arena.alloc(?[]const u8, count);
        var kept = false;
        for (values, 0..) |*value, medium| {
            value.* = if (library.settings.file.get(section, try mediumKey(arena, name, medium))) |text| try arena.dupe(u8, text) else null;
            if (value.* != null) kept = true;
        }
        return if (kept) values else &.{};
    }

    fn mediumKey(arena: Allocator, name: []const u8, medium: usize) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "{s}{d}", .{ name, medium + 1 });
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

    /// The installation the settings call `id`.
    pub fn find(library: *const Library, id: []const u8) ?Installation {
        return library.items.items[library.indexOf(id) orelse return null];
    }

    /// The installation of `game` that is in `folder`.
    pub fn at(library: *const Library, game: *const Game, folder: []const u8) Allocator.Error!?Installation {
        for (library.items.items) |installation| {
            if (installation.game != game) continue;
            if (try paths.same(library.memory.child_allocator, installation.folder, folder)) return installation;
        }
        return null;
    }

    /// The folders of all the installations but `id`, in `arena`: also those of the entries this version
    /// doesn't understand.
    pub fn foldersBut(library: *const Library, arena: Allocator, id: ?[]const u8) Allocator.Error![]const []const u8 {
        var folders: std.ArrayList([]const u8) = .empty;
        var ids = library.settings.list(section_kind);
        while (ids.next()) |other| {
            if (id) |own| if (std.ascii.eqlIgnoreCase(own, other)) continue;
            const folder = library.settings.file.get(try Settings.sectionOf(arena, section_kind, other), key.folder) orelse continue;
            try folders.append(arena, try arena.dupe(u8, folder));
        }
        return folders.items;
    }

    pub const New = struct {
        game: *const Game,
        /// The game's by default. It gets a number where it is taken.
        name: ?[]const u8 = null,
        folder: []const u8,
        release: ?[]const u8 = null,
        /// The folder, when the launcher made it.
        made: ?disk.Origin,
        engine: ?[]const u8,
        /// The version it stays on, in place of an engine of its own.
        pinned: ?Version = null,
        incomplete: bool = false,
        /// Another installation's launch options, of which it gets those that last.
        options: []const launch_options.Chosen = &.{},
    };

    /// Adds an installation and selects it. When its folder is already in the list, the
    /// installation that is there is selected as it is.
    pub fn add(library: *Library, new: New) !void {
        const arena = library.memory.allocator();
        const file = &library.settings.file;
        if (try library.at(new.game, new.folder)) |there| return library.select(there.id);
        const id = try library.settings.newId(arena, section_kind, new.game.id);
        const name = try library.newName(new.name orelse new.game.name);
        const section = try Settings.sectionOf(arena, section_kind, id);
        // The folder first: a path the file can't hold then leaves nothing behind.
        try file.set(section, key.folder, new.folder);
        try file.set(section, key.game, new.game.id);
        try file.set(section, key.name, name);
        try library.setMade(section, new.made);
        if (new.engine) |engine| try file.set(section, key.engine, engine);
        if (new.incomplete) try file.set(section, key.incomplete, yes);
        try library.items.append(arena, .{
            .id = id,
            .game = new.game,
            .folder = try arena.dupe(u8, new.folder),
            .name = name,
            .made = new.made,
            .engine = if (new.engine) |engine| try arena.dupe(u8, engine) else null,
            .incomplete = new.incomplete,
        });
        for (try launch_options.only(arena, new.options, .installation)) |one| try library.setOption(id, one.option, one.value);
        if (new.pinned) |version| try library.pin(id, version);
        if (new.release) |release| try library.setRelease(id, release);
        try library.show(library.items.items.len - 1);
    }

    fn setMade(library: *Library, section: []const u8, made: ?disk.Origin) !void {
        const file = &library.settings.file;
        try file.set(section, key.made, if (made == null) no else yes);
        const origin = made orelse return file.remove(section, key.origin);
        try file.set(section, key.origin, try std.fmt.allocPrint(library.memory.allocator(), "{f}", .{origin}));
    }

    /// `base`, with a number where an installation has that name already.
    fn newName(library: *Library, base: []const u8) Allocator.Error![]const u8 {
        var name = base;
        var number: usize = 2;
        search: while (true) : (number += 1) {
            for (library.items.items) |installation| if (std.ascii.eqlIgnoreCase(installation.name, name)) {
                name = try std.fmt.allocPrint(library.memory.allocator(), "{s} {d}", .{ base, number });
                continue :search;
            };
            return name;
        }
    }

    /// Makes the installation `id` the one the launcher shows.
    pub fn select(library: *Library, id: []const u8) !void {
        try library.show(library.indexOf(id) orelse return);
    }

    fn show(library: *Library, index: usize) !void {
        try library.settings.file.set(settings_file.own_section, selected_key, library.items.items[index].id);
        library.selected = index;
    }

    /// Takes the installation `id` off the list, and leaves its files alone. When it was the selected
    /// one, the one after it is, or else the one before.
    pub fn remove(library: *Library, id: []const u8) !void {
        const index = library.indexOf(id) orelse return;
        const file = &library.settings.file;
        const own = settings_file.own_section;
        if (library.isPlayed(id)) try file.remove(own, played_key);
        const left = library.items.items.len - 1;
        const selected: ?usize = if (left == 0) null else if (library.selected) |shown|
            @min(if (shown > index) shown - 1 else shown, left - 1)
        else
            null;
        try file.removeSection(try Settings.sectionOf(library.memory.allocator(), section_kind, library.items.items[index].id));
        _ = library.items.orderedRemove(index);
        library.selected = null;
        if (selected) |shown| try library.show(shown) else try file.remove(own, selected_key);
    }

    /// Notes that the installation `id` is the one played last. Returns whether another was.
    pub fn setPlayed(library: *Library, id: []const u8) !bool {
        if (library.isPlayed(id)) return false;
        try library.settings.file.set(settings_file.own_section, played_key, id);
        return true;
    }

    fn isPlayed(library: *const Library, id: []const u8) bool {
        const played = library.settings.file.get(settings_file.own_section, played_key) orelse return false;
        return std.ascii.eqlIgnoreCase(played, id);
    }

    /// Gives the installation `id` another name, without the spaces around it. Does nothing when no
    /// name is left.
    pub fn rename(library: *Library, id: []const u8, name: []const u8) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const kept = try arena.dupe(u8, std.mem.trim(u8, name, " \t"));
        if (kept.len == 0) return;
        try library.settings.file.set(try Settings.sectionOf(arena, section_kind, installation.id), key.name, kept);
        installation.name = kept;
    }

    /// Notes the release that the installation `id` is installed from.
    pub fn setRelease(library: *Library, id: []const u8, release: []const u8) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const kept = try arena.dupe(u8, release);
        try library.settings.file.set(try Settings.sectionOf(arena, section_kind, installation.id), key.release, kept);
        installation.release = kept;
    }

    /// Notes that the files of the installation `id` are in `folder` now, and which folder that is when the
    /// launcher made it. What the old folder was like is forgotten.
    pub fn relocate(library: *Library, id: []const u8, folder: []const u8, made: ?disk.Origin) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const kept = try arena.dupe(u8, folder);
        const section = try Settings.sectionOf(arena, section_kind, installation.id);
        try library.settings.file.set(section, key.folder, folder);
        installation.folder = kept;
        installation.condition = null;
        installation.origin = null;
        try library.setMade(section, made);
        installation.made = made;
    }

    /// Keeps what the install of the installation `id` was given, to resume it. A path that the
    /// settings can't hold is left out, and the player asked for it again. None of them is copied yet.
    pub fn setDiscs(library: *Library, id: []const u8, sources: []const contract.Request.Source) Allocator.Error!void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const file = &library.settings.file;
        const section = try Settings.sectionOf(arena, section_kind, installation.id);
        const discs = try arena.alloc(?[]const u8, installation.game.media.len);
        @memset(discs, null);
        for (sources) |source| discs[source.medium] = try arena.dupe(u8, source.path);
        for (discs, 0..) |*disc, medium| {
            const name = try mediumKey(arena, key.disc, medium);
            try file.remove(section, try mediumKey(arena, key.whole, medium));
            if (disc.*) |path| if (file.set(section, name, path)) |_| continue else |err| switch (err) {
                error.OutOfMemory => |other| return other,
                error.Unwritable => disc.* = null,
            };
            try file.remove(section, name);
        }
        installation.discs = if (sources.len > 0) discs else &.{};
        installation.whole = &.{};
    }

    /// Keeps the advanced options that the install of the installation `id` was given, to resume it: null for none.
    pub fn setInstallOptions(library: *Library, id: []const u8, options: ?*const Options) !void {
        const installation = library.find(id) orelse return;
        const arena = library.memory.allocator();
        const file = &library.settings.file;
        const section = try Settings.sectionOf(arena, section_kind, installation.id);
        for (installation.game.options, 0..) |option, index| {
            const name = try std.mem.concat(arena, u8, &.{ key.install_option, option.field.id });
            if (options) |given| if (given.isOn(index)) {
                try file.set(section, name, switch (given.values[index]) {
                    .path => |path| path,
                    else => yes,
                });
                continue;
            };
            try file.remove(section, name);
        }
    }

    /// The value of the option at `index` of the game's that the install of the installation `id` was
    /// given. Null when it was left at its default.
    pub fn installOptionOf(library: *Library, id: []const u8, index: usize) Allocator.Error!?Value {
        const installation = library.find(id) orelse return null;
        const arena = library.memory.allocator();
        const option = installation.game.options[index];
        const text = library.settings.file.get(try Settings.sectionOf(arena, section_kind, installation.id), try std.mem.concat(arena, u8, &.{ key.install_option, option.field.id })) orelse return null;
        return switch (option.field.kind) {
            .path => .{ .path = text },
            else => .{ .toggle = std.ascii.eqlIgnoreCase(text, yes) },
        };
    }

    /// Keeps which media the install of the installation `id` had copied whole with `engine` when it
    /// stopped.
    pub fn setWhole(library: *Library, id: []const u8, media: []const usize, engine: []const u8) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const section = try Settings.sectionOf(arena, section_kind, installation.id);
        for (media) |medium| try library.settings.file.set(section, try mediumKey(arena, key.whole, medium), engine);
        installation.whole = try library.readMedia(section, key.whole, installation.game.media.len);
    }

    /// Marks the installation `id` as one whose install didn't end, or takes the mark off, and with it
    /// what that install was given.
    pub fn setIncomplete(library: *Library, id: []const u8, incomplete: bool) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const section = try Settings.sectionOf(library.memory.allocator(), section_kind, installation.id);
        const file = &library.settings.file;
        if (incomplete) try file.set(section, key.incomplete, yes) else try file.remove(section, key.incomplete);
        installation.incomplete = incomplete;
        if (incomplete) return;
        try library.setDiscs(id, &.{});
        try library.setInstallOptions(id, null);
    }

    /// Sets a launch option of the installation `id`, which must take the value.
    pub fn setOption(library: *Library, id: []const u8, option: *const launch_options.Option, value: Value) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const file = &library.settings.file;
        const changed = try launch_options.with(arena, installation.game.launch_options, installation.options, option, value);
        if (option.lasts == .installation) {
            const section = try Settings.sectionOf(arena, section_kind, installation.id);
            const name = try optionKey(arena, option);
            const kept = launch_options.valueOf(changed, option);
            if (kept.eql(option.field.default())) try file.remove(section, name) else try file.set(section, name, try launch_options.Option.write(arena, kept));
        }
        installation.options = changed;
    }

    /// Forgets the launch options that were for one start of the installation `id`.
    pub fn forgetStart(library: *Library, id: []const u8) Allocator.Error!void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        installation.options = try launch_options.only(library.memory.allocator(), installation.options, .installation);
    }

    /// Notes what the folder of the installation `id` was found to be like.
    pub fn setCondition(library: *Library, id: []const u8, condition: Condition) Allocator.Error!void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        installation.condition = try condition.dupe(library.memory.allocator());
    }

    /// Notes which folder that of the installation `id` was found to be.
    pub fn setOrigin(library: *Library, id: []const u8, origin: ?disk.Origin) void {
        library.items.items[library.indexOf(id) orelse return].origin = origin;
    }

    /// Notes which media the folder of the installation `id` was found to lack.
    pub fn setMissing(library: *Library, id: []const u8, missing: contract.MediaSet) void {
        library.items.items[library.indexOf(id) orelse return].missing = missing;
    }

    /// Gives the installation `id` the engine whose id is `engine`, or none of its own. It doesn't stay
    /// on a version any more.
    pub fn setEngine(library: *Library, id: []const u8, engine: ?[]const u8) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const section = try Settings.sectionOf(arena, section_kind, installation.id);
        if (engine) |given| try library.settings.file.set(section, key.engine, given) else try library.settings.file.remove(section, key.engine);
        installation.engine = if (engine) |given| try arena.dupe(u8, given) else null;
        try library.settings.file.remove(section, key.version);
        installation.pinned = null;
    }

    /// Has the installation `id` stay on the managed version `version`, in place of an engine of its own.
    /// The version is kept and not the engine's id, so that it is known once that engine is gone.
    pub fn pin(library: *Library, id: []const u8, version: Version) !void {
        const installation = &library.items.items[library.indexOf(id) orelse return];
        const arena = library.memory.allocator();
        const text = try std.fmt.allocPrint(arena, "{f}", .{version});
        try library.setEngine(id, null);
        try library.settings.file.set(try Settings.sectionOf(arena, section_kind, installation.id), key.version, text);
        installation.pinned = Version.parse(text) catch unreachable;
    }

    /// Takes the engine `id` from every installation that has it.
    pub fn forgetEngine(library: *Library, id: []const u8) Allocator.Error!void {
        for (library.items.items) |*installation| {
            if (!std.ascii.eqlIgnoreCase(installation.engine orelse continue, id)) continue;
            try library.settings.file.remove(try Settings.sectionOf(library.memory.allocator(), section_kind, installation.id), key.engine);
            installation.engine = null;
        }
    }
};

/// A folder that the launcher made.
const test_origin: disk.Origin = .{ .folder = 12, .born = 345 };
const test_games = [_]*const Game{&stand_in.game};

fn newInstallation(folder: []const u8) Library.New {
    return .{ .game = &stand_in.game, .folder = folder, .made = null, .engine = null };
}

test "the installations are found again in the settings" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    {
        var library: Library = try .load(testing.allocator, &settings, &test_games);
        defer library.deinit();
        try testing.expectEqual(null, library.current());
        try library.add(.{ .game = &stand_in.game, .folder = "/games/one", .made = test_origin, .engine = "engine-1" });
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
        .made = test_origin,
        .engine = "engine-1",
    }, library.items.items[0]);
    // The last one added is the one the launcher shows.
    const current = library.current().?;
    try testing.expectEqualStrings("stand-in-2", current.id);
    try testing.expect(current.made == null);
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

test "an installation is taken off the list, and another is shown" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    for ([_][]const u8{ "/games/one", "/games/two", "/games/three" }) |folder| try library.add(newInstallation(folder));
    try library.add(newInstallation("/games/two"));
    // One that isn't shown leaves the one that is.
    try library.remove("stand-in-1");
    try testing.expectEqualStrings("/games/two", library.current().?.folder);
    try library.remove("stand-in-2");
    try testing.expectEqualStrings("/games/three", library.current().?.folder);
    try testing.expectEqualStrings("stand-in-3", settings.file.get("Launcher", "Installation").?);
    try library.remove("stand-in-9");
    try library.remove("stand-in-3");
    try testing.expectEqual(null, library.current());
    try testing.expectEqual(null, settings.file.get("Launcher", "Installation"));
    try testing.expectEqual(null, settings.file.get("Installation stand-in-3", "Folder"));
}

test "the installation played last is the one shown at the start" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    for ([_][]const u8{ "/games/one", "/games/two", "/games/three" }) |folder| try library.add(newInstallation(folder));
    try library.select("stand-in-2");
    try testing.expectEqualStrings("/games/two", library.current().?.folder);
    // One that isn't in the list changes nothing.
    try library.select("stand-in-9");
    try testing.expectEqualStrings("/games/two", library.current().?.folder);
    // Before any was played, the one shown last.
    {
        var again: Library = try .load(testing.allocator, &settings, &test_games);
        defer again.deinit();
        try testing.expectEqualStrings("stand-in-2", again.current().?.id);
    }
    try testing.expect(try library.setPlayed("stand-in-2"));
    try testing.expect(!try library.setPlayed("stand-in-2"));
    try library.select("stand-in-1");
    {
        var again: Library = try .load(testing.allocator, &settings, &test_games);
        defer again.deinit();
        try testing.expectEqualStrings("stand-in-2", again.current().?.id);
    }
    // Once it is off the list, the one shown last again.
    try library.remove("stand-in-3");
    try testing.expectEqualStrings("stand-in-2", settings.file.get("Launcher", "Played").?);
    try library.remove("stand-in-2");
    try testing.expectEqual(null, settings.file.get("Launcher", "Played"));
    var again: Library = try .load(testing.allocator, &settings, &test_games);
    defer again.deinit();
    try testing.expectEqualStrings("stand-in-1", again.current().?.id);
}

test "an installation has the name the player gives it, and a new one a name of its own" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    for ([_][]const u8{ "/games/one", "/games/two" }) |folder| try library.add(newInstallation(folder));
    try testing.expectEqualStrings("Stand-in Game", library.items.items[0].name);
    try testing.expectEqualStrings("Stand-in Game 2", library.items.items[1].name);
    try library.rename("stand-in-1", "  With mods ");
    try testing.expectEqualStrings("With mods", library.find("stand-in-1").?.name);
    // A name of spaces is no name.
    try library.rename("stand-in-1", "  ");
    try testing.expectError(error.Unwritable, library.rename("stand-in-1", "two\nlines"));
    var again: Library = try .load(testing.allocator, &settings, &test_games);
    defer again.deinit();
    try testing.expectEqualStrings("With mods", again.find("stand-in-1").?.name);
    try testing.expectEqualStrings("Stand-in Game 2", again.find("stand-in-2").?.name);
    try testing.expectEqualStrings("/games/one", again.find("stand-in-1").?.folder);
}

test "only a folder the launcher made, with something in it, can be deleted" {
    var installation: Installation = .{ .id = "one", .game = &stand_in.game, .folder = "/games/one", .name = "One", .made = test_origin, .engine = null };
    // Before the launcher has looked.
    try testing.expect(!installation.isDeletable() and !installation.isWhole());
    // Another folder is there, or nothing tells.
    installation.condition = .writable;
    for ([_]?disk.Origin{ null, .{ .folder = 12, .born = 346 }, .{ .folder = 13, .born = 345 } }) |origin| {
        installation.origin = origin;
        try testing.expect(!installation.isDeletable());
    }
    installation.origin = test_origin;
    for ([_]struct { Condition, bool, bool, bool }{
        .{ .writable, false, true, true },
        .{ .{ .read_only = error.AccessDenied }, false, true, true },
        .{ .{ .absent = .{ .missing = "game.dat" } }, false, false, false },
        .{ .{ .absent = .{ .missing = "game.dat" } }, true, true, false },
        .{ .{ .absent = .no_folder }, true, false, false },
        .{ .writable, true, true, false },
    }) |example| {
        const condition, const incomplete, const deletable, const whole = example;
        installation.condition = condition;
        installation.incomplete = incomplete;
        installation.made = test_origin;
        try testing.expectEqual(deletable, installation.isDeletable());
        try testing.expectEqual(whole, installation.isWhole());
        installation.made = null;
        try testing.expect(!installation.isDeletable());
    }
}

test "the folders of the other installations are known, even of a game this version doesn't know" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    settings.file.deinit();
    settings.file = try .parse(testing.allocator, "[Installation other-1]\nGame=other\nFolder=/other\n");
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    for ([_][]const u8{ "/games/one", "/games/two" }) |folder| try library.add(newInstallation(folder));
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "/other", "/games/two" }), try library.foldersBut(memory.allocator(), "stand-in-1"));
    try testing.expectEqual(3, (try library.foldersBut(memory.allocator(), null)).len);
}

test "the launch options that last are found again, each with its installation" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    {
        var library: Library = try .load(testing.allocator, &settings, &test_games);
        defer library.deinit();
        try library.add(newInstallation("/games/one"));
        try library.add(newInstallation("/games/two"));
        try library.setOption("stand-in-1", &stand_in.quick, .{ .toggle = true });
        try library.setOption("stand-in-1", &stand_in.level, .{ .text = "3" });
        try library.setOption("stand-in-2", &stand_in.more, .{ .text = "\"C:\\My Mods\\\" ; # = [x]" });
        try library.setOption("stand-in-2", &stand_in.quick, .{ .toggle = true });
        try library.setOption("stand-in-2", &stand_in.quick, .{ .toggle = false });
        try testing.expectEqual(2, library.find("stand-in-1").?.options.len);
        try testing.expectError(error.Unwritable, library.setOption("stand-in-1", &stand_in.more, .{ .text = "a\nb" }));
        try testing.expectEqual(2, library.find("stand-in-1").?.options.len);
    }
    // One written by a later version, and one for a single start, which the settings can't bring back.
    try settings.file.set("Installation stand-in-1", "Option later", "yes");
    try settings.file.set("Installation stand-in-1", "Option level", "4");
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try testing.expectEqualDeep(@as([]const launch_options.Chosen, &.{
        .{ .option = &stand_in.quick, .value = .{ .toggle = true } },
    }), library.find("stand-in-1").?.options);
    try testing.expectEqualDeep(@as([]const launch_options.Chosen, &.{
        .{ .option = &stand_in.more, .value = .{ .text = "\"C:\\My Mods\\\" ; # = [x]" } },
    }), library.find("stand-in-2").?.options);
    try testing.expectEqual(null, settings.file.get("Installation stand-in-2", "Option quick"));
    try testing.expectEqualStrings("yes", settings.file.get("Installation stand-in-1", "Option later").?);
}

test "an installation that moved keeps all but its folder" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try library.add(.{ .game = &stand_in.game, .folder = "/games/one", .made = test_origin, .engine = "engine-1" });
    try library.setCondition("stand-in-1", .writable);
    try testing.expectError(error.Unwritable, library.relocate("stand-in-1", "/two\nlines", null));
    try testing.expectEqualStrings("/games/one", library.current().?.folder);
    try library.relocate("stand-in-1", "/games/moved", null);
    var again: Library = try .load(testing.allocator, &settings, &test_games);
    defer again.deinit();
    for ([_]Installation{ library.current().?, again.current().? }) |installation| {
        try testing.expectEqualStrings("/games/moved", installation.folder);
        // The launcher deletes only what it made, and the player chose this one.
        try testing.expect(installation.made == null);
        try testing.expectEqualStrings("engine-1", installation.engine.?);
        try testing.expectEqual(null, installation.condition);
    }
    try testing.expectEqual(null, settings.file.get("Installation stand-in-1", "MadeFolder"));
}

test "an entry that doesn't tell which folder the launcher made has the player's" {
    for ([_][]const u8{ "Made=yes\n", "Made=yes\nMadeFolder=none\n", "Made=no\nMadeFolder=c-159\n" }) |lines| {
        var settings: Settings = try .load(testing.allocator, testing.io, null);
        defer settings.deinit();
        const text = try std.mem.concat(testing.allocator, u8, &.{ "[Installation stand-in-1]\nGame=stand-in\nFolder=/games/one\n", lines });
        defer testing.allocator.free(text);
        settings.file.deinit();
        settings.file = try .parse(testing.allocator, text);
        var library: Library = try .load(testing.allocator, &settings, &test_games);
        defer library.deinit();
        try testing.expectEqual(null, library.current().?.made);
    }
}

test "the mark of an install that didn't end is kept until it is taken off" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try library.add(.{ .game = &stand_in.game, .folder = "/games/one", .made = test_origin, .engine = null, .incomplete = true });
    try library.add(newInstallation("/games/two"));
    try testing.expectEqual(null, settings.file.get("Installation stand-in-2", "Incomplete"));
    {
        var again: Library = try .load(testing.allocator, &settings, &test_games);
        defer again.deinit();
        try testing.expect(again.find("stand-in-1").?.incomplete);
        try testing.expect(!again.find("stand-in-2").?.incomplete);
    }
    try library.setIncomplete("stand-in-1", false);
    try library.setIncomplete("stand-in-2", true);
    var again: Library = try .load(testing.allocator, &settings, &test_games);
    defer again.deinit();
    try testing.expect(!again.find("stand-in-1").?.incomplete);
    try testing.expect(again.find("stand-in-2").?.incomplete);
}

test "the engine is given to one installation alone" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try library.setEngine("stand-in-2", "engine-1");
    try library.add(newInstallation("/games/one"));
    try library.add(newInstallation("/games/two"));
    try library.setEngine("stand-in-2", "engine-2");
    try testing.expectEqual(null, library.items.items[0].engine);
    try testing.expectEqualStrings("engine-2", library.current().?.engine.?);
    try testing.expectEqualStrings("engine-2", settings.file.get("Installation stand-in-2", "Engine").?);
    try library.setEngine("stand-in-2", null);
    try testing.expectEqual(null, library.current().?.engine);
    try testing.expectEqual(null, settings.file.get("Installation stand-in-2", "Engine"));
}

test "an installation stays on a version, or has an engine of its own" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    try library.add(.{ .game = &stand_in.game, .folder = "/games/one", .made = null, .engine = "engine-1" });
    try library.pin("stand-in-1", try .parse("1.1.0-rc.9"));
    try library.add(.{ .game = &stand_in.game, .folder = "/games/two", .made = null, .engine = null, .pinned = try .parse("1.2.0") });
    // Written by hand.
    try library.add(newInstallation("/games/three"));
    try settings.file.set("Installation stand-in-3", "Version", "latest");
    {
        var again: Library = try .load(testing.allocator, &settings, &test_games);
        defer again.deinit();
        for ([_]Library{ library, again }) |list| {
            try testing.expectEqual(null, list.items.items[0].engine);
            try testing.expectFmt("1.1.0-rc.9", "{f}", .{list.items.items[0].pinned.?});
            try testing.expectFmt("1.2.0", "{f}", .{list.items.items[1].pinned.?});
            try testing.expectEqual(null, list.items.items[2].pinned);
        }
    }
    try library.setEngine("stand-in-1", "engine-1");
    try library.setEngine("stand-in-2", null);
    for (library.items.items) |installation| try testing.expectEqual(null, installation.pinned);
    try testing.expectEqual(null, settings.file.get("Installation stand-in-1", "Version"));
    try testing.expectEqual(null, settings.file.get("Installation stand-in-2", "Version"));
}

test "an engine that is gone is taken from every installation that has it" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    for ([_][]const u8{ "/games/one", "/games/two", "/games/three" }, [_][]const u8{ "engine-1", "engine-2", "engine-1" }) |folder, engine| {
        try library.add(newInstallation(folder));
        try library.setEngine(library.current().?.id, engine);
    }
    try library.forgetEngine("engine-1");
    var again: Library = try .load(testing.allocator, &settings, &test_games);
    defer again.deinit();
    for ([_]Library{ library, again }) |list| {
        try testing.expectEqual(null, list.items.items[0].engine);
        try testing.expectEqualStrings("engine-2", list.items.items[1].engine.?);
        try testing.expectEqual(null, list.items.items[2].engine);
    }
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
    try testing.expect(library.current().?.made == null);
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

test "the discs of an install are kept until it succeeds" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    {
        var library: Library = try .load(testing.allocator, &settings, &test_games);
        defer library.deinit();
        for ([_][]const u8{ "/games/one", "/games/two" }) |folder| {
            try library.add(newInstallation(folder));
            const id = library.current().?.id;
            try library.setIncomplete(id, true);
            try library.setDiscs(id, &.{ .{ .medium = 0, .path = "/discs/old" }, .{ .medium = 1, .path = "/discs/two" } });
        }
        // The settings can't hold the first one.
        try library.setDiscs("stand-in-1", &.{ .{ .medium = 0, .path = "/discs\n/one" }, .{ .medium = 1, .path = "/discs/three" } });
        for ([_][]const u8{ "stand-in-1", "stand-in-2" }) |id| try library.setWhole(id, &.{1}, "Engine 1.1.0");
        try library.setIncomplete("stand-in-2", false);
    }
    var library: Library = try .load(testing.allocator, &settings, &test_games);
    defer library.deinit();
    const discs = library.find("stand-in-1").?.discs;
    try testing.expectEqual(null, discs[0]);
    try testing.expectEqualStrings("/discs/three", discs[1].?);
    try testing.expectEqual(null, library.find("stand-in-1").?.whole[0]);
    try testing.expectEqualStrings("Engine 1.1.0", library.find("stand-in-1").?.whole[1].?);
    try testing.expectEqual(0, library.find("stand-in-2").?.discs.len);
    try testing.expectEqual(0, library.find("stand-in-2").?.whole.len);
    // An install that starts again has copied nothing yet.
    try library.setDiscs("stand-in-1", &.{.{ .medium = 1, .path = "/discs/three" }});
    try testing.expectEqual(0, library.find("stand-in-1").?.whole.len);
    try testing.expectEqual(null, settings.file.get("Installation stand-in-1", "Whole2"));
    try testing.expectEqual(null, settings.file.get("Installation stand-in-2", "Disc1"));
}
