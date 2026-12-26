//! StarLancer, played by OpenReliant.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const contract = @import("../core/game.zig");
const Game = contract.Game;
const Setting = @import("../core/game_settings.zig").Setting;
const openreliant = @import("openreliant.zig");

pub const game: Game = .{
    .id = "starlancer",
    .name = "StarLancer",
    .engine = &openreliant.engine,
    .inspect = inspect,
    .arguments = arguments,
    .settings = .{ .file = "starlancer.ini", .settings = &settings },
    .mods = &openreliant.mods,
};

const settings = [_]Setting{
    volume("Mastervolume", "Master volume", "Everything you hear", 127),
    volume("Musicvolume", "Music volume", "Menus and missions", 80),
    volume("Fxvolume", "Effects volume", "Weapons, engines and explosions", 80),
    volume("Speechvolume", "Speech volume", "Voices", 127),
};

/// One of the volumes the game keeps, with the value it has without a line of its own.
fn volume(key: []const u8, label: []const u8, explanation: []const u8, default: i32) Setting {
    return .{
        .section = "Sound",
        .key = key,
        .field = .{
            .id = key,
            .group = "Sound",
            .label = label,
            .explanation = explanation,
            .kind = .{ .range = .{ .min = 0, .max = 127, .default = default } },
        },
    };
}

/// The files a folder needs to count as the game, which are the ones OpenReliant looks for before it
/// starts, in its order. Each comes with the other names it goes by.
const needed = [_][]const []const u8{
    &.{"resource.hog"},
    &.{"tcachehw.dat"},
    &.{"shipstats.bin"},
    // The Russian release has the second.
    &.{ "LANGUAGE.DLL", "RANGUAGE.DLL" },
};

/// The folder OpenReliant's guide installs the game in, which is looked at before the others.
const suggested_folder = "StarLancer";

/// Finds the game in `path`, or else in a folder directly in it, as OpenReliant does when it isn't
/// given a folder. OpenReliant doesn't look inside the folder it is given.
fn inspect(arena: Allocator, io: Io, path: []const u8) contract.InspectError!contract.Inspection {
    var folder = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        error.FileNotFound, error.NotDir => .no_folder,
        else => .{ .unreadable = err },
    };
    defer folder.close(io);
    var folders: std.ArrayList([]const u8) = .empty;
    const missing = missingFile(arena, io, folder, &folders) catch |err| return switch (err) {
        error.OutOfMemory, error.Canceled => |other| other,
        else => .{ .unreadable = err },
    };
    const file = missing orelse return .{ .installed = try arena.dupe(u8, path) };

    std.mem.sort([]const u8, folders.items, {}, isBefore);
    for (folders.items) |name| {
        // One that can't be read isn't the game's.
        var inside = folder.openDir(io, name, .{ .iterate = true }) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            else => continue,
        };
        defer inside.close(io);
        const lacks = missingFile(arena, io, inside, null) catch |err| switch (err) {
            error.OutOfMemory, error.Canceled => |other| return other,
            else => continue,
        };
        if (lacks == null) return .{ .installed = try std.fs.path.join(arena, &.{ path, name }) };
    }
    return .{ .missing = file };
}

/// The first of the game's files that `folder` lacks, or null when it has them all. Names match in
/// any case, as they do for OpenReliant on every system. Adds the folders inside it to `folders`.
fn missingFile(arena: Allocator, io: Io, folder: Io.Dir, folders: ?*std.ArrayList([]const u8)) !?[]const u8 {
    var found: [needed.len]bool = @splat(false);
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind != .directory) for (needed, &found) |names, *has| {
            for (names) |name| if (std.ascii.eqlIgnoreCase(entry.name, name)) {
                has.* = true;
            };
        };
        if (folders) |list| if (entry.kind == .directory or entry.kind == .sym_link) {
            try list.append(arena, try arena.dupe(u8, entry.name));
        };
    }
    for (needed, found) |names, has| if (!has) return names[0];
    return null;
}

fn isBefore(_: void, a: []const u8, b: []const u8) bool {
    const a_suggested = std.ascii.eqlIgnoreCase(a, suggested_folder);
    const b_suggested = std.ascii.eqlIgnoreCase(b, suggested_folder);
    if (a_suggested != b_suggested) return a_suggested;
    return std.mem.lessThan(u8, a, b);
}

fn arguments(arena: Allocator, folder: []const u8) Allocator.Error![]const []const u8 {
    return arena.dupe([]const u8, &.{folder});
}

/// The words that are this game's alone: its name, and the names of its discs' and folder's files.
/// `src/architecture.zig` checks that they appear nowhere outside this part, in any case.
pub const own_words = [_][]const u8{
    "starlancer",
    "lancer.cab",
    "setupenu.dll",
    "tcachehw.dat",
    "language.dll",
    "ranguage.dll",
    "itaclang.dll",
    "resource.hog",
    "cd1.hog",
    "cd2.hog",
    "shipstats.bin",
};

const testing = std.testing;
const SettingsFile = @import("../core/game_settings.zig").File;

/// Makes the files `names`, empty, in `folder` of `tmp`.
fn makeFiles(tmp: *testing.TmpDir, folder: []const u8, names: []const []const u8) !void {
    try tmp.dir.createDirPath(testing.io, folder);
    var made = try tmp.dir.openDir(testing.io, folder, .{});
    defer made.close(testing.io);
    for (names) |name| try made.writeFile(testing.io, .{ .sub_path = name, .data = "made up" });
}

const whole_game = [_][]const u8{ "RESOURCE.HOG", "tcachehw.dat", "ShipStats.bin", "language.dll" };

test inspect {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const Case = struct { path: []const u8, installed: ?[]const u8 = null, missing: ?[]const u8 = null };

    // Names in any case, and the Russian release's own name for the strings.
    try makeFiles(&tmp, "whole", &whole_game);
    try makeFiles(&tmp, "russian", &.{ "resource.hog", "tcachehw.dat", "shipstats.bin", "RANGUAGE.DLL" });
    // The first missing in the order OpenReliant has, not in the folder's.
    try makeFiles(&tmp, "empty", &.{});
    try makeFiles(&tmp, "partial", &.{ "resource.hog", "language.dll" });
    try makeFiles(&tmp, "no-strings", &.{ "resource.hog", "tcachehw.dat", "shipstats.bin" });
    try makeFiles(&tmp, "folder-as-file/resource.hog", &.{});
    // One folder down, the suggested name first, then by name, and no deeper.
    try makeFiles(&tmp, "outer/copy", &whole_game);
    try makeFiles(&tmp, "outer/a-mod", &.{"resource.hog"});
    try makeFiles(&tmp, "both/a-copy", &whole_game);
    try makeFiles(&tmp, "both/starlancer", &whole_game);
    try makeFiles(&tmp, "deep/one/two", &whole_game);
    // The folder that was picked wins over one inside it.
    try makeFiles(&tmp, "nested", &whole_game);
    try makeFiles(&tmp, "nested/starlancer", &whole_game);

    for ([_]Case{
        .{ .path = "whole", .installed = "whole" },
        .{ .path = "russian", .installed = "russian" },
        .{ .path = "empty", .missing = "resource.hog" },
        .{ .path = "partial", .missing = "tcachehw.dat" },
        .{ .path = "no-strings", .missing = "LANGUAGE.DLL" },
        .{ .path = "folder-as-file", .missing = "resource.hog" },
        .{ .path = "outer", .installed = "outer/copy" },
        .{ .path = "both", .installed = "both/starlancer" },
        .{ .path = "deep", .missing = "resource.hog" },
        .{ .path = "nested", .installed = "nested" },
    }) |case| {
        const inspection = try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, case.path }));
        if (case.installed) |folder| {
            const expected = try std.fs.path.resolve(arena, &.{ root, folder });
            try testing.expectEqualStrings(expected, inspection.installed);
        } else try testing.expectEqualStrings(case.missing.?, inspection.missing);
    }
    for ([_][]const u8{ "nowhere", "whole/language.dll" }) |path| {
        const inspection = try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, path }));
        try testing.expectEqual(contract.Inspection.no_folder, inspection);
    }
}

test "the four volumes are read from the game's file, and nothing else of it changes" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // Shaped like the file OpenReliant leaves.
    const start = "[Sound]\r\nMastervolume=100\r\nFxvolume=20\r\n";
    const end = "Speechvolume=126\r\n[Device]\r\nView=1\r\ngamma=110\r\nXres=640\r\n\r\n[KeyConfig]\r\nJoystickInvert=1\r\n\r\n" ++
        "[OpenReliant]\r\nOriginal=1\r\nSomeFutureKey = \"kept as it is\"\r\n\r\n[OpenReliantMods]\r\nb.hog=1\r\na=0\r\n\r\n[CallsignList]\r\nname00=SAMPLE\r\n";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "StarLancer.ini", .data = start ++ "Musicvolume=30\r\n" ++ end });
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var file: SettingsFile = try .open(testing.allocator, testing.io, folder, game.settings.?.file);
    defer file.deinit();
    for (game.settings.?.settings, [_]i32{ 100, 30, 20, 126 }) |setting, expected| {
        try testing.expectEqual(expected, setting.read(&file.document).range);
    }
    try file.set(testing.io, game.settings.?.settings[1], .{ .range = 31 });
    const written = try tmp.dir.readFileAlloc(testing.io, "StarLancer.ini", arena, .unlimited);
    try testing.expectEqualStrings(start ++ "Musicvolume=31\r\n" ++ end, written);
}

test "without a file, the volumes are the game's own" {
    var document: @import("../core/profile.zig").Document = .init(testing.allocator);
    defer document.deinit();
    for (game.settings.?.settings, [_]i32{ 127, 80, 80, 127 }) |setting, expected| {
        try testing.expectEqual(expected, setting.read(&document).range);
    }
}

test "looking at the game's folder changes nothing in it" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try makeFiles(&tmp, ".", &whole_game);
    const before = try listing(arena, tmp.dir);
    const inspection = try game.inspect(arena, testing.io, try tmp.dir.realPathFileAlloc(testing.io, ".", arena));
    try testing.expect(inspection == .installed);
    try testing.expectEqualStrings(before, try listing(arena, tmp.dir));
}

/// The names, sizes and times of the files in `folder`, as text.
fn listing(arena: Allocator, folder: Io.Dir) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    var entries = folder.iterate();
    while (try entries.next(testing.io)) |entry| {
        const stat = try folder.statFile(testing.io, entry.name, .{});
        try text.print(arena, "{s} {d} {d}\n", .{ entry.name, stat.size, stat.mtime.nanoseconds });
    }
    return text.items;
}

test "the game is played from its folder" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const given = try game.arguments(memory.allocator(), "C:\\Games\\here");
    try testing.expectEqual(1, given.len);
    try testing.expectEqualStrings("C:\\Games\\here", given[0]);
}
