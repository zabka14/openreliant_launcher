//! The engines: the programs that play the games. `Engine` describes one, as data, and `Engines` is
//! the list of those the launcher can start on this machine, which it keeps in its settings.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const Game = @import("game.zig").Game;
const paths = @import("paths.zig");
const process = @import("process.zig");
const settings_file = @import("settings.zig");
const Settings = settings_file.Settings;
const stand_in = @import("stand_in.zig");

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
    /// The name of the log it writes in the game's folder, afresh at each run.
    log: []const u8,
    /// The page where a player reports a problem with it.
    report: []const u8,
    /// The page that lists the problems reported with it, where a release it doesn't know is reported.
    issues: []const u8,

    pub fn supports(engine: *const Engine, version: Version) bool {
        return version.order(engine.minimum) != .lt;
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
};

/// An engine answers at once. The time leaves room for a system that checks a new program first.
const answer_limits: process.Limits = .{ .time = .fromSeconds(15), .output = 4096 };

/// Asks the program at `path` for its version. A program that isn't named as the engine is refused
/// without being run: it may be one that does something else when it starts.
pub fn ask(arena: Allocator, io: Io, engine: *const Engine, path: []const u8) (Allocator.Error || Io.Cancelable)!Answer {
    if (!engine.isNamed(path)) return .stranger;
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
/// has to be there.
pub fn askAgain(arena: Allocator, io: Io, installed: Installed) (Allocator.Error || Io.Cancelable)!Answer {
    switch (installed.kind) {
        .external => return ask(arena, io, installed.engine, installed.program),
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
};

/// The engines on this machine. Each is a section of the settings, `[Engine <id>]`. The changes made
/// here are kept once the settings are saved.
pub const Engines = struct {
    memory: std.heap.ArenaAllocator,
    settings: *Settings,
    items: std.ArrayList(Installed) = .empty,
    /// The id of the engine the player chose last, which a new installation gets.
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

    /// Makes the engine `id` of the list the one for new installations.
    pub fn choose(engines: *Engines, id: []const u8) !void {
        try engines.settings.file.set(settings_file.own_section, chosen_key, id);
        engines.chosen = try engines.memory.allocator().dupe(u8, id);
    }

    /// Adds the program at `path`, which answered `version`, and returns it. One that is already in
    /// the list keeps its id, and takes the version.
    pub fn add(engines: *Engines, engine: *const Engine, kind: Kind, path: []const u8, version: Version) !Installed {
        const arena = engines.memory.allocator();
        const text = try std.fmt.allocPrint(arena, "{f}", .{version});
        const kept = Version.parse(text) catch unreachable;
        const file = &engines.settings.file;
        for (engines.items.items) |*installed| {
            if (installed.engine != engine or !try paths.same(engines.memory.child_allocator, installed.program, path)) continue;
            const section = try Settings.sectionOf(arena, section_kind, installed.id);
            try file.set(section, key.version, text);
            try file.set(section, key.kind, @tagName(kind));
            installed.version = kept;
            installed.kind = kind;
            installed.answer = .{ .version = kept };
            return installed.*;
        }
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
        installed.answer = switch (answer) {
            .version => |version| .{ .version = try copyOf(arena, version) },
            .too_old => |version| .{ .too_old = try copyOf(arena, version) },
            .stranger, .unstartable => answer,
        };
        if (answer != .version) return false;
        const version = installed.answer.?.version;
        const before = try std.fmt.allocPrint(arena, "{f}", .{installed.version});
        const now = try std.fmt.allocPrint(arena, "{f}", .{version});
        installed.version = version;
        if (std.mem.eql(u8, before, now)) return false;
        try engines.settings.file.set(try Settings.sectionOf(arena, section_kind, installed.id), key.version, now);
        return true;
    }

    fn copyOf(arena: Allocator, version: Version) Allocator.Error!Version {
        return Version.parse(try std.fmt.allocPrint(arena, "{f}", .{version})) catch unreachable;
    }
};

const testing = std.testing;

fn testAsk(program: *stand_in.Program, reply: stand_in.Program.Reply) !Answer {
    try program.reply("version", reply);
    return ask(program.arena(), testing.io, &stand_in.engine, program.path);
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
    try testing.expectEqual(error.FileNotFound, (try ask(program.arena(), testing.io, &stand_in.engine, missing)).unstartable);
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
    try testing.expect(!try again.answered(id, try askAgain(program.arena(), testing.io, again.find(id).?)));
    try testing.expect(again.find(id).?.isUsable());
    try program.reply("version", .{ .stdout = "engine 1.1.0\n" });
    try testing.expect(try again.answered(id, try askAgain(program.arena(), testing.io, again.find(id).?)));
    try testing.expectFmt("1.1.0", "{f}", .{again.find(id).?.version});
    try testing.expectEqualStrings("1.1.0", settings.file.get("Engine stand-in-engine-1", "Version").?);

    // An old one isn't used, and the settings keep the version that was.
    try program.reply("version", .{ .stdout = "engine 1.0.2\n" });
    try testing.expect(!try again.answered(id, try askAgain(program.arena(), testing.io, again.find(id).?)));
    try testing.expect(!again.find(id).?.isUsable());
    try testing.expectEqualStrings("1.1.0", settings.file.get("Engine stand-in-engine-1", "Version").?);
}

test "a managed engine only has to be there" {
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    var installed: Installed = .{ .id = "a", .engine = &stand_in.engine, .kind = .managed, .program = program.path, .version = try .parse("1.1.0") };
    try testing.expectFmt("1.1.0", "{f}", .{(try askAgain(program.arena(), testing.io, installed)).version});
    try testing.expectError(error.FileNotFound, program.tmp.dir.access(testing.io, "arguments.txt", .{}));
    installed.version = try .parse("1.0.2");
    try testing.expect(try askAgain(program.arena(), testing.io, installed) == .too_old);
    installed.program = try std.fs.path.join(program.arena(), &.{ program.folder, "engine-gone" });
    try testing.expectEqual(error.FileNotFound, (try askAgain(program.arena(), testing.io, installed)).unstartable);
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
