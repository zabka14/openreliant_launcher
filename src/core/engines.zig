//! The engines: the programs that play the games. `Engine` describes one, as data, and `Engines` is
//! the list of those the launcher can start on this machine, which it keeps in its settings.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const disk = @import("disk.zig");
const Game = @import("game.zig").Game;
const paths = @import("paths.zig");
const process = @import("process.zig");
const settings_file = @import("settings.zig");
const Settings = settings_file.Settings;
const stand_in = @import("stand_in.zig");
const system = @import("system.zig");

/// A version of an engine. A pre-release comes before its release, and what follows a `+` doesn't
/// count.
pub const Version = std.SemanticVersion;

/// What the launcher knows of an engine.
pub const Engine = struct {
    /// What the settings call it, made as a game's id is.
    id: []const u8,
    /// Its name, as the player reads it.
    name: []const u8,
    /// Its program's name without an extension, which is also how it introduces itself: asked for
    /// its version, it answers this name and the version.
    program: []const u8,
    /// The repository on GitHub that has its releases, the only one it is downloaded from.
    repository: []const u8,
    /// The oldest version the launcher can drive.
    minimum: Version,
    /// The oldest systems it runs on, for those that it needs a recent one of.
    systems: []const system.Needed = &.{},
    /// The name of the log it writes in the game's folder, afresh at each run.
    log: []const u8,
    /// The page where a player reports a problem with it.
    report: []const u8,
    /// The page that lists the problems reported with it, where a release it doesn't know is reported.
    issues: []const u8,

    /// The page of all its releases.
    pub fn releases(engine: *const Engine, arena: Allocator) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "https://github.com/{s}/releases", .{engine.repository});
    }

    pub fn supports(engine: *const Engine, version: Version) bool {
        return version.order(engine.minimum) != .lt;
    }

    /// The system that it needs, when `major`, the version of this one (`system.major`), is too old for it.
    pub fn newerSystem(engine: *const Engine, major: ?u32) ?[]const u8 {
        for (engine.systems) |needed| if (needed.os == builtin.os.tag and (major orelse return null) < needed.major) return needed.name;
        return null;
    }

    /// The version in what the program answered, or null when it doesn't answer as this engine.
    pub fn versionIn(engine: *const Engine, answer: []const u8) ?[]const u8 {
        const line = std.mem.trimEnd(u8, answer, "\r\n");
        if (!std.mem.startsWith(u8, line, engine.program)) return null;
        const rest = line[engine.program.len..];
        if (rest.len < 2 or rest[0] != ' ') return null;
        _ = Version.parse(rest[1..]) catch return null;
        return rest[1..];
    }

    /// Whether a file can be this engine's program by its name, which starts with the engine's.
    fn isNamed(engine: *const Engine, path: []const u8) bool {
        return std.ascii.startsWithIgnoreCase(std.fs.path.basename(path), engine.program);
    }
};

/// What a program answered when asked for its version.
pub const Answer = union(enum) {
    version: Version,
    /// It is the engine, in a version too old for the launcher.
    too_old: Version,
    /// It isn't the engine.
    stranger,
    unstartable: anyerror,

    /// A copy in `arena`.
    pub fn dupe(answer: Answer, arena: Allocator) Allocator.Error!Answer {
        return switch (answer) {
            .version => |version| .{ .version = try copyOf(arena, version) },
            .too_old => |version| .{ .too_old = try copyOf(arena, version) },
            .stranger, .unstartable => answer,
        };
    }

    fn copyOf(arena: Allocator, version: Version) Allocator.Error!Version {
        return Version.parse(try std.fmt.allocPrint(arena, "{f}", .{version})) catch unreachable;
    }
};

/// An engine answers at once. The time leaves room for a system that checks a new program first.
const answer_limits: process.Limits = .{ .time = .fromSeconds(15), .output = 4096 };

/// Asks the program at `path`, which the player has, for its version. A program that isn't named as the
/// engine of `game` is refused without being run: it may be one that does something else when it starts. So
/// is one that is on a disc, or that came with a mod.
pub fn ask(arena: Allocator, io: Io, game: *const Game, path: []const u8) (Allocator.Error || Io.Cancelable)!Answer {
    if (!game.engine.isNamed(path)) return .stranger;
    checkPlace(arena, io, game, path) catch |err| return switch (err) {
        error.OutOfMemory, error.Canceled => |other| other,
        else => .{ .unstartable = err },
    };
    return askOwn(arena, io, game.engine, path);
}

fn checkPlace(arena: Allocator, io: Io, game: *const Game, path: []const u8) !void {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    if (disk.isOptical(file)) return error.OnDisc;
    if (try isInMod(arena, io, game, path) or try isInMod(arena, io, game, try Io.Dir.cwd().realPathFileAlloc(io, path, arena))) return error.InMod;
}

/// Whether the file at `path` is in the folder of the mods of an installed game.
fn isInMod(arena: Allocator, io: Io, game: *const Game, path: []const u8) !bool {
    const folder = (game.mods orelse return false).folder;
    var place = path;
    while (std.fs.path.dirname(place)) |parent| : (place = parent) {
        if (!std.ascii.eqlIgnoreCase(std.fs.path.basename(parent), folder)) continue;
        const above = std.fs.path.dirname(parent) orelse return false;
        const found = try game.inspect(arena, io, above, null);
        // It also finds a game in a folder of the one it looks at.
        if (found == .installed and std.mem.eql(u8, found.installed, above)) return true;
    }
    return false;
}

/// Asks a program that the launcher has put in its own folder, as `ask` does.
pub fn askOwn(arena: Allocator, io: Io, engine: *const Engine, path: []const u8) (Allocator.Error || Io.Cancelable)!Answer {
    const result = process.run(arena, io, &.{ path, "--version" }, answer_limits) catch |err| return switch (err) {
        error.OutOfMemory, error.Canceled => |other| other,
        error.Timeout, error.StreamTooLong => .stranger,
        else => .{ .unstartable = err },
    };
    if (!result.term.success()) return .stranger;
    const version = Version.parse(engine.versionIn(result.stdout) orelse return .stranger) catch unreachable;
    return if (engine.supports(version)) .{ .version = version } else .{ .too_old = version };
}

/// Whether an engine that is in the list can still be used. An external one is asked again, since the
/// player may have replaced its program; the launcher looks after a managed one, whose program only
/// has to be there. `game` is one that it plays.
pub fn askAgain(arena: Allocator, io: Io, game: *const Game, installed: Installed) (Allocator.Error || Io.Cancelable)!Answer {
    switch (installed.kind) {
        .external => return ask(arena, io, game, installed.program),
        .managed => {
            Io.Dir.cwd().access(io, installed.program, .{}) catch |err| return switch (err) {
                error.Canceled => |canceled| canceled,
                else => .{ .unstartable = err },
            };
            // The oldest version can be raised by a new launcher.
            return if (installed.engine.supports(installed.version)) .{ .version = installed.version } else .{ .too_old = installed.version };
        },
    }
}

/// Who looks after an engine's program.
pub const Kind = enum {
    /// The launcher: it is in the launcher's own folder.
    managed,
    /// The player: the launcher runs it where it is, and never changes or deletes it.
    external,
};

/// An engine that is on this machine.
pub const Installed = struct {
    /// What the settings call it.
    id: []const u8,
    engine: *const Engine,
    kind: Kind,
    /// The path of its program.
    program: []const u8,
    /// As the program gave it when the launcher last asked.
    version: Version,
    /// What the program answered since the launcher started, which the settings don't keep. Null
    /// until it has: an engine is used only once it answered with a version the launcher drives.
    answer: ?Answer = null,

    pub fn isUsable(installed: Installed) bool {
        return if (installed.answer) |answer| answer == .version else false;
    }

    /// Whether it is a version of `engine` that the launcher looks after.
    fn isManaged(installed: Installed, engine: *const Engine) bool {
        return installed.kind == .managed and installed.engine == engine;
    }
};

/// The engines on this machine. Each is a section of the settings, `[Engine <id>]`, and each engine
/// of a game has one for the version in use, `[Versions <engine>]`. The changes made here are kept
/// once the settings are saved.
pub const Engines = struct {
    memory: std.heap.ArenaAllocator,
    settings: *Settings,
    items: std.ArrayList(Installed) = .empty,
    /// The id of the engine the player chose last. When it is external, a new installation gets it.
    chosen: ?[]const u8 = null,

    /// In the launcher's own section.
    const chosen_key = "Engine";
    const section_kind = "Engine";
    const key = struct {
        const engine = "Engine";
        const kind = "Kind";
        const program = "Program";
        const version = "Version";
    };
    const versions_kind = "Versions";
    const versions_key = struct {
        const current = "Current";
        const previous = "Previous";
        const left = "Left";
    };

    /// Reads the list from `settings`, which must outlive it. An entry this version doesn't
    /// understand, such as an engine none of `games` has, stays in the settings and out of the list.
    pub fn load(gpa: Allocator, settings: *Settings, games: []const *const Game) Allocator.Error!Engines {
        var engines: Engines = .{ .memory = .init(gpa), .settings = settings };
        errdefer engines.deinit();
        var ids = settings.list(section_kind);
        while (ids.next()) |id| {
            if (engines.find(id) != null) continue;
            if (try engines.read(id, games)) |installed| try engines.items.append(engines.memory.allocator(), installed);
        }
        if (settings.file.get(settings_file.own_section, chosen_key)) |id| {
            engines.chosen = try engines.memory.allocator().dupe(u8, id);
        }
        return engines;
    }

    pub fn deinit(engines: *Engines) void {
        engines.memory.deinit();
        engines.* = undefined;
    }

    fn read(engines: *Engines, id: []const u8, games: []const *const Game) Allocator.Error!?Installed {
        const arena = engines.memory.allocator();
        const file = &engines.settings.file;
        const section = try Settings.sectionOf(arena, section_kind, id);
        const name = file.get(section, key.engine) orelse return null;
        const engine = for (games) |game| {
            if (std.mem.eql(u8, game.engine.id, name)) break game.engine;
        } else return null;
        const program = file.get(section, key.program) orelse return null;
        const version = file.get(section, key.version) orelse return null;
        return .{
            .id = try arena.dupe(u8, id),
            .engine = engine,
            .kind = std.meta.stringToEnum(Kind, file.get(section, key.kind) orelse return null) orelse return null,
            .program = try arena.dupe(u8, program),
            .version = Version.parse(try arena.dupe(u8, version)) catch return null,
        };
    }

    /// The engine the settings call `id`.
    pub fn find(engines: *const Engines, id: []const u8) ?Installed {
        for (engines.items.items) |installed| if (std.ascii.eqlIgnoreCase(installed.id, id)) return installed;
        return null;
    }

    /// The managed version `version` of `engine`. Null when it isn't there.
    pub fn at(engines: *const Engines, engine: *const Engine, version: Version) ?Installed {
        for (engines.items.items) |installed| {
            if (installed.isManaged(engine) and installed.version.order(version) == .eq) return installed;
        }
        return null;
    }

    /// Makes the engine `id` of the list the one for new installations.
    pub fn choose(engines: *Engines, id: []const u8) !void {
        try engines.settings.file.set(settings_file.own_section, chosen_key, id);
        engines.chosen = try engines.memory.allocator().dupe(u8, id);
    }

    /// The managed version of `engine` in use, which every installation that follows updates is played
    /// by: the one `use` was last told, or the latest one. Null when there is none.
    pub fn inUse(engines: *const Engines, engine: *const Engine) ?Installed {
        return engines.noted(engine, versions_key.current) orelse {
            var latest: ?Installed = null;
            for (engines.items.items) |installed| {
                if (!installed.isManaged(engine) or !engine.supports(installed.version)) continue;
                if (latest) |best| if (installed.version.order(best.version) != .gt) continue;
                latest = installed;
            }
            return latest;
        };
    }

    /// The version to go back to from the one in use: the one that was before it, or else the latest
    /// older one. Null when no older one can be used.
    pub fn before(engines: *const Engines, engine: *const Engine) ?Installed {
        const current = engines.inUse(engine) orelse return null;
        if (engines.noted(engine, versions_key.previous)) |previous| {
            if (previous.isUsable() and previous.version.order(current.version) == .lt) return previous;
        }
        return engines.latestOlder(current, true);
    }

    /// The latest version that the player went back from. Null once they have one as recent again.
    /// Until the next change.
    pub fn left(engines: *const Engines, engine: *const Engine) ?Version {
        return Version.parse(engines.note(engine, versions_key.left) orelse return null) catch null;
    }

    /// Makes the managed version `id` the one in use. When it is older than the one before it, the
    /// player goes back, which `left` tells from then on.
    pub fn use(engines: *Engines, id: []const u8) !void {
        const installed = engines.find(id).?;
        std.debug.assert(installed.kind == .managed);
        const engine = installed.engine;
        const file = &engines.settings.file;
        const section = try Settings.sectionOf(engines.memory.allocator(), versions_kind, engine.id);
        if (engines.inUse(engine)) |current| switch (installed.version.order(current.version)) {
            .eq => {},
            .gt => {
                try file.set(section, versions_key.previous, current.id);
                if (engines.left(engine)) |version| if (installed.version.order(version) != .lt) try file.remove(section, versions_key.left);
            },
            .lt => {
                try file.remove(section, versions_key.previous);
                const farther = if (engines.left(engine)) |version| version.order(current.version) == .gt else false;
                if (!farther) try file.set(section, versions_key.left, try std.fmt.allocPrint(engines.memory.allocator(), "{f}", .{current.version}));
            },
        };
        try file.set(section, versions_key.current, installed.id);
    }

    /// Takes the engine `id` off the list, and leaves its files alone. When it was the version in
    /// use, `heir` is from then on.
    pub fn remove(engines: *Engines, id: []const u8) !void {
        const index = for (engines.items.items, 0..) |installed, index| {
            if (std.ascii.eqlIgnoreCase(installed.id, id)) break index;
        } else return;
        const installed = engines.items.items[index];
        const file = &engines.settings.file;
        const arena = engines.memory.allocator();
        const own = settings_file.own_section;
        const versions = try Settings.sectionOf(arena, versions_kind, installed.engine.id);
        const current = engines.inUse(installed.engine);
        if (installed.kind == .managed and current != null and std.mem.eql(u8, current.?.id, installed.id)) {
            if (engines.heir(installed)) |next| try engines.use(next.id) else try file.remove(versions, versions_key.current);
        }
        if (engines.note(installed.engine, versions_key.previous)) |previous| {
            if (std.ascii.eqlIgnoreCase(previous, installed.id)) try file.remove(versions, versions_key.previous);
        }
        if (engines.chosen) |chosen| if (std.ascii.eqlIgnoreCase(chosen, installed.id)) {
            try file.remove(own, chosen_key);
            engines.chosen = null;
        };
        try file.removeSection(try Settings.sectionOf(arena, section_kind, installed.id));
        _ = engines.items.orderedRemove(index);
    }

    /// The managed version that takes the place of `installed` once it is removed: the latest older
    /// one, or else the latest of the others.
    pub fn heir(engines: *const Engines, installed: Installed) ?Installed {
        if (engines.latestOlder(installed, true)) |older| return older;
        var latest: ?Installed = null;
        for (engines.items.items) |other| {
            if (!other.isManaged(installed.engine) or !other.isUsable() or std.mem.eql(u8, other.id, installed.id)) continue;
            if (latest) |best| if (other.version.order(best.version) != .gt) continue;
            latest = other;
        }
        return latest;
    }

    /// The managed versions of `engine` that aren't kept when `count` older than the one in use are:
    /// first the one to go back to, then the latest ones. In `arena`.
    pub fn outdated(engines: *const Engines, arena: Allocator, engine: *const Engine, count: usize) Allocator.Error![]const Installed {
        const current = engines.inUse(engine) orelse return &.{};
        var older: std.ArrayList(Installed) = .empty;
        for (engines.items.items) |installed| {
            if (installed.isManaged(engine) and installed.version.order(current.version) == .lt) try older.append(arena, installed);
        }
        const first = if (engines.before(engine)) |previous| previous.id else "";
        std.mem.sort(Installed, older.items, first, struct {
            fn comesFirst(kept: []const u8, a: Installed, b: Installed) bool {
                if (std.mem.eql(u8, a.id, kept)) return !std.mem.eql(u8, b.id, kept);
                if (std.mem.eql(u8, b.id, kept)) return false;
                return a.version.order(b.version) == .gt;
            }
        }.comesFirst);
        return older.items[@min(count, older.items.len)..];
    }

    fn latestOlder(engines: *const Engines, than: Installed, usable: bool) ?Installed {
        var latest: ?Installed = null;
        for (engines.items.items) |installed| {
            if (!installed.isManaged(than.engine) or (usable and !installed.isUsable())) continue;
            if (installed.version.order(than.version) != .lt) continue;
            if (latest) |best| if (installed.version.order(best.version) != .gt) continue;
            latest = installed;
        }
        return latest;
    }

    /// What the settings hold of the versions of `engine`, until the next change.
    fn note(engines: *const Engines, engine: *const Engine, name: []const u8) ?[]const u8 {
        var buffer: [128]u8 = undefined;
        const section = std.fmt.bufPrint(&buffer, "{s} {s}", .{ versions_kind, engine.id }) catch return null;
        return engines.settings.file.get(section, name);
    }

    /// The managed version whose id the settings hold as `name`.
    fn noted(engines: *const Engines, engine: *const Engine, name: []const u8) ?Installed {
        const installed = engines.find(engines.note(engine, name) orelse return null) orelse return null;
        return if (installed.isManaged(engine)) installed else null;
    }

    /// Adds the program at `path`, which answered `version`, and returns it. One that is already in
    /// the list keeps its id, and takes the version. A managed one stays managed.
    pub fn add(engines: *Engines, engine: *const Engine, kind: Kind, path: []const u8, version: Version) !Installed {
        const arena = engines.memory.allocator();
        const text = try std.fmt.allocPrint(arena, "{f}", .{version});
        const kept = Version.parse(text) catch unreachable;
        const file = &engines.settings.file;
        for (engines.items.items) |*installed| {
            if (installed.engine != engine or !try paths.same(engines.memory.child_allocator, installed.program, path)) continue;
            const section = try Settings.sectionOf(arena, section_kind, installed.id);
            try file.set(section, key.version, text);
            if (kind == .managed) {
                try file.set(section, key.kind, @tagName(kind));
                installed.kind = kind;
            }
            installed.version = kept;
            installed.answer = .{ .version = kept };
            return installed.*;
        }
        // One that is only added doesn't take the place of the version in use.
        if (kind == .managed and engines.noted(engine, versions_key.current) == null) if (engines.inUse(engine)) |current| {
            try file.set(try Settings.sectionOf(arena, versions_kind, engine.id), versions_key.current, current.id);
        };
        const id = try engines.settings.newId(arena, section_kind, engine.id);
        const section = try Settings.sectionOf(arena, section_kind, id);
        // The path first: a path the file can't hold then leaves nothing behind.
        try file.set(section, key.program, path);
        try file.set(section, key.engine, engine.id);
        try file.set(section, key.kind, @tagName(kind));
        try file.set(section, key.version, text);
        const installed: Installed = .{ .id = id, .engine = engine, .kind = kind, .program = try arena.dupe(u8, path), .version = kept, .answer = .{ .version = kept } };
        try engines.items.append(arena, installed);
        return installed;
    }

    /// Notes what the program of the engine `id` answers now. Returns whether that changed what the
    /// settings hold: the program was replaced by another version the launcher drives.
    pub fn answered(engines: *Engines, id: []const u8, answer: Answer) !bool {
        const installed = for (engines.items.items) |*installed| {
            if (std.ascii.eqlIgnoreCase(installed.id, id)) break installed;
        } else return false;
        const arena = engines.memory.allocator();
        installed.answer = try answer.dupe(arena);
        if (answer != .version) return false;
        const version = installed.answer.?.version;
        const was = try std.fmt.allocPrint(arena, "{f}", .{installed.version});
        const now = try std.fmt.allocPrint(arena, "{f}", .{version});
        installed.version = version;
        if (std.mem.eql(u8, was, now)) return false;
        try engines.settings.file.set(try Settings.sectionOf(arena, section_kind, installed.id), key.version, now);
        return true;
    }
};

const testing = std.testing;

test "a program that came with a mod isn't run, nor is one that is again in the list" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    const arena = program.arena();
    const dir = program.tmp.dir;
    const name = std.fs.path.basename(program.path);
    try dir.createDirPath(testing.io, "game/Mods/one/deep");
    const moved = try std.fs.path.join(arena, &.{ program.folder, "game", "Mods", "one", "deep", name });
    try dir.copyFile(name, Io.Dir.cwd(), moved, testing.io, .{});
    const installed: Installed = .{ .id = "", .engine = &stand_in.engine, .kind = .external, .program = moved, .version = stand_in.engine.minimum };
    // Without a game above, the folder is any other.
    for ([_]bool{ false, true }) |is_mod| {
        if (is_mod) try dir.writeFile(testing.io, .{ .sub_path = "game/game.dat", .data = "" });
        for ([_]Answer{ try ask(arena, testing.io, &stand_in.game, moved), try askAgain(arena, testing.io, &stand_in.game, installed) }) |answer| {
            if (is_mod) try testing.expectEqual(error.InMod, answer.unstartable) else try testing.expect(answer != .unstartable);
        }
        const ran = dir.deleteFile(testing.io, "game/Mods/one/deep/arguments.txt");
        if (is_mod) try testing.expectError(error.FileNotFound, ran) else try ran;
    }
}

fn testAsk(program: *stand_in.Program, reply: stand_in.Program.Reply) !Answer {
    try program.reply("version", reply);
    return ask(program.arena(), testing.io, &stand_in.game, program.path);
}

test "an engine is known by its answer, and an old one is refused" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    const answer = try testAsk(&program, .{ .stdout = "engine 1.1.0-rc.9\n" });
    try testing.expectFmt("1.1.0-rc.9", "{f}", .{answer.version});
    try testing.expectEqualStrings("--version\n", try program.arguments());
    try testing.expectFmt("1.0.2", "{f}", .{(try testAsk(&program, .{ .stdout = "engine 1.0.2\n" })).too_old});
}

test "a program that answers anything else isn't the engine" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    for ([_]stand_in.Program.Reply{
        .{},
        .{ .stdout = "engine\n" },
        .{ .stdout = "engineering 1.1.0\n" },
        .{ .stdout = "engine one\n" },
        .{ .stdout = "engine 1.1.0\nand more\n" },
        .{ .stdout = "engine 1.1.0\n", .exit = 1 },
        .{ .stderr = "engine 1.1.0\n" },
    }) |reply| try testing.expectEqual(Answer.stranger, try testAsk(&program, reply));
}

test "a program with another name isn't run" {
    var program: stand_in.Program = try .create("setup");
    defer program.destroy();
    try testing.expectEqual(Answer.stranger, try testAsk(&program, .{ .stdout = "engine 1.1.0\n" }));
    try testing.expectError(error.FileNotFound, program.tmp.dir.access(testing.io, "arguments.txt", .{}));
}

test "a program that can't be started says why" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    const missing = try std.fs.path.join(program.arena(), &.{ program.folder, "engine-gone" });
    try testing.expectEqual(error.FileNotFound, (try ask(program.arena(), testing.io, &stand_in.game, missing)).unstartable);
}

const test_games = [_]*const Game{&stand_in.game};

test "the engines are found again in the settings" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    {
        var engines: Engines = try .load(testing.allocator, &settings, &test_games);
        defer engines.deinit();
        const first = try engines.add(&stand_in.engine, .external, "/here/engine", try .parse("1.1.0-rc.9"));
        const second = try engines.add(&stand_in.engine, .managed, "/there/engine", try .parse("1.1.0"));
        try testing.expectEqualStrings("stand-in-engine-1", first.id);
        try testing.expectEqualStrings("stand-in-engine-2", second.id);
        try testing.expectEqual(null, engines.chosen);
        try engines.choose(first.id);
    }
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    try testing.expectEqual(2, engines.items.items.len);
    const first = engines.find("stand-in-engine-1").?;
    try testing.expectEqual(&stand_in.engine, first.engine);
    try testing.expectEqual(Kind.external, first.kind);
    try testing.expectEqualStrings("/here/engine", first.program);
    try testing.expectFmt("1.1.0-rc.9", "{f}", .{first.version});
    try testing.expectEqual(Kind.managed, engines.find("stand-in-engine-2").?.kind);
    try testing.expectEqual(null, engines.find("stand-in-engine-3"));
    try testing.expectEqualStrings("stand-in-engine-1", engines.chosen.?);
}

test "a program that is already in the list takes its new version" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    _ = try engines.add(&stand_in.engine, .external, "/here/engine", try .parse("1.1.0-rc.9"));
    const again = try engines.add(&stand_in.engine, .external, "/here/engine", try .parse("1.1.0"));
    try testing.expectEqualStrings("stand-in-engine-1", again.id);
    try testing.expectEqual(1, engines.items.items.len);
    try testing.expectFmt("1.1.0", "{f}", .{engines.find(again.id).?.version});
    try testing.expectEqualStrings("1.1.0", settings.file.get("Engine stand-in-engine-1", "Version").?);
}

/// Adds managed versions of the stand-in engine, whose ids follow their order.
fn addVersions(engines: *Engines, versions: []const []const u8) !void {
    for (versions) |version| {
        const path = try std.fmt.allocPrint(engines.memory.allocator(), "/store/{s}/engine", .{version});
        _ = try engines.add(&stand_in.engine, .managed, path, try .parse(version));
    }
}

test "the version in use stays until another is put in use, and going back is kept in mind" {
    const engine = &stand_in.engine;
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    {
        var engines: Engines = try .load(testing.allocator, &settings, &test_games);
        defer engines.deinit();
        try testing.expectEqual(null, engines.inUse(engine));
        _ = try engines.add(engine, .external, "/mine/engine", try .parse("9.0.0"));
        try testing.expectEqual(null, engines.inUse(engine));
        try addVersions(&engines, &.{ "1.1.0", "1.2.0", "1.1.5" });
        try testing.expectFmt("1.1.0", "{f}", .{engines.inUse(engine).?.version});
        // Settings that don't say take the latest.
        try settings.file.removeSection("Versions stand-in-engine");
        try testing.expectFmt("1.2.0", "{f}", .{engines.inUse(engine).?.version});
        try engines.use("stand-in-engine-2");
        try testing.expectFmt("1.2.0", "{f}", .{engines.left(engine).?});
        try testing.expectEqual(null, engines.before(engine));
        // An update keeps in mind which version was before it, whatever others there are.
        try addVersions(&engines, &.{"1.3.0"});
        try testing.expectFmt("1.1.0", "{f}", .{engines.inUse(engine).?.version});
        try engines.use("stand-in-engine-5");
        try testing.expectEqual(null, engines.left(engine));
        try testing.expectFmt("1.1.0", "{f}", .{engines.before(engine).?.version});
        try engines.use("stand-in-engine-3");
        try engines.use("stand-in-engine-4");
        // The latest version left is the one that counts, and an update short of it doesn't end it.
        try testing.expectFmt("1.3.0", "{f}", .{engines.left(engine).?});
        try testing.expectFmt("1.1.0", "{f}", .{engines.before(engine).?.version});
        try engines.use("stand-in-engine-3");
        try testing.expectFmt("1.3.0", "{f}", .{engines.left(engine).?});
    }
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    try testing.expectFmt("1.2.0", "{f}", .{engines.inUse(engine).?.version});
    try testing.expectFmt("1.3.0", "{f}", .{engines.left(engine).?});
    // Not before it was found to be there.
    try testing.expectEqual(null, engines.before(engine));
}

test "the versions that aren't kept are the oldest, but never the one before" {
    const engine = &stand_in.engine;
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    try addVersions(&engines, &.{ "1.1.0", "1.1.5", "1.2.0", "1.3.0", "1.4.0" });
    _ = try engines.add(engine, .external, "/mine/engine", try .parse("1.1.0-rc.9"));
    try engines.use("stand-in-engine-2");
    try engines.use("stand-in-engine-4");
    for ([_]struct { usize, []const []const u8 }{
        .{ 0, &.{ "1.1.5", "1.2.0", "1.1.0" } },
        .{ 1, &.{ "1.2.0", "1.1.0" } },
        .{ 2, &.{"1.1.0"} },
        .{ 9, &.{} },
    }) |case| {
        const outdated = try engines.outdated(memory.allocator(), engine, case[0]);
        try testing.expectEqual(case[1].len, outdated.len);
        for (case[1], outdated) |expected, installed| try testing.expectFmt(expected, "{f}", .{installed.version});
    }
}

test "a version that is removed leaves its place to an older one, or else to the latest" {
    const engine = &stand_in.engine;
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    try addVersions(&engines, &.{ "1.1.0", "1.2.0", "1.3.0" });
    try engines.choose("stand-in-engine-2");
    try engines.use("stand-in-engine-2");
    try engines.remove("stand-in-engine-2");
    try testing.expectEqual(null, engines.chosen);
    try testing.expectEqual(null, settings.file.get("Engine stand-in-engine-2", "Program"));
    try testing.expectFmt("1.1.0", "{f}", .{engines.inUse(engine).?.version});
    try engines.remove("stand-in-engine-1");
    try testing.expectFmt("1.3.0", "{f}", .{engines.inUse(engine).?.version});
    try testing.expectEqual(null, engines.before(engine));
    try engines.remove("stand-in-engine-3");
    try testing.expectEqual(null, engines.inUse(engine));
    try engines.remove("stand-in-engine-9");
    var again: Engines = try .load(testing.allocator, &settings, &test_games);
    defer again.deinit();
    try testing.expectEqual(0, again.items.items.len);
}

test "a managed version picked by hand stays managed" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    try addVersions(&engines, &.{"1.1.0"});
    try testing.expectEqual(Kind.managed, (try engines.add(&stand_in.engine, .external, "/store/1.1.0/engine", try .parse("1.1.0"))).kind);
    try testing.expectEqualStrings("managed", settings.file.get("Engine stand-in-engine-1", "Kind").?);
}

test "an engine is asked again, and its new version is kept" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    const id = (try engines.add(&stand_in.engine, .external, program.path, try .parse("1.1.0-rc.9"))).id;
    try testing.expect(engines.find(id).?.isUsable());

    // One read from the settings hasn't been asked yet.
    var again: Engines = try .load(testing.allocator, &settings, &test_games);
    defer again.deinit();
    try testing.expect(!again.find(id).?.isUsable());
    try program.reply("version", .{ .stdout = "engine 1.1.0-rc.9\n" });
    try testing.expect(!try again.answered(id, try askAgain(program.arena(), testing.io, &stand_in.game, again.find(id).?)));
    try testing.expect(again.find(id).?.isUsable());
    try program.reply("version", .{ .stdout = "engine 1.1.0\n" });
    try testing.expect(try again.answered(id, try askAgain(program.arena(), testing.io, &stand_in.game, again.find(id).?)));
    try testing.expectFmt("1.1.0", "{f}", .{again.find(id).?.version});
    try testing.expectEqualStrings("1.1.0", settings.file.get("Engine stand-in-engine-1", "Version").?);

    // An old one isn't used, and the settings keep the version that was.
    try program.reply("version", .{ .stdout = "engine 1.0.2\n" });
    try testing.expect(!try again.answered(id, try askAgain(program.arena(), testing.io, &stand_in.game, again.find(id).?)));
    try testing.expect(!again.find(id).?.isUsable());
    try testing.expectEqualStrings("1.1.0", settings.file.get("Engine stand-in-engine-1", "Version").?);
}

test "a managed engine only has to be there" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    var installed: Installed = .{ .id = "a", .engine = &stand_in.engine, .kind = .managed, .program = program.path, .version = try .parse("1.1.0") };
    try testing.expectFmt("1.1.0", "{f}", .{(try askAgain(program.arena(), testing.io, &stand_in.game, installed)).version});
    try testing.expectError(error.FileNotFound, program.tmp.dir.access(testing.io, "arguments.txt", .{}));
    installed.version = try .parse("1.0.2");
    try testing.expect(try askAgain(program.arena(), testing.io, &stand_in.game, installed) == .too_old);
    installed.program = try std.fs.path.join(program.arena(), &.{ program.folder, "engine-gone" });
    try testing.expectEqual(error.FileNotFound, (try askAgain(program.arena(), testing.io, &stand_in.game, installed)).unstartable);
}

test "entries this version doesn't understand stay in the settings" {
    const text =
        \\[Engine other-1]
        \\Engine=other
        \\Kind=external
        \\Program=/other
        \\Version=1.0.0
        \\
        \\[Engine stand-in-engine-1]
        \\Engine=stand-in-engine
        \\Kind=borrowed
        \\Program=/borrowed
        \\Version=1.1.0
        \\
    ;
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    settings.file.deinit();
    settings.file = try .parse(testing.allocator, text);
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    try testing.expectEqual(0, engines.items.items.len);
    const added = try engines.add(&stand_in.engine, .external, "/here/engine", try .parse("1.1.0"));
    try testing.expectEqualStrings("stand-in-engine-2", added.id);
    try testing.expect(std.mem.startsWith(u8, settings.file.text(), text));
}

test "a path the settings can't hold is refused, and nothing is added" {
    var settings: Settings = try .load(testing.allocator, testing.io, null);
    defer settings.deinit();
    var engines: Engines = try .load(testing.allocator, &settings, &test_games);
    defer engines.deinit();
    try testing.expectError(error.Unwritable, engines.add(&stand_in.engine, .external, "/two\nlines/engine", try .parse("1.1.0")));
    try testing.expectEqual(0, engines.items.items.len);
    try testing.expectEqualStrings("", settings.file.text());
}
