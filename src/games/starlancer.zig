//! StarLancer, played by OpenReliant.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const contract = @import("../core/game.zig");
const Game = contract.Game;
const stand_in = @import("../core/stand_in.zig");
const Disc = @import("disc.zig").Disc;
const readImage = @import("disc.zig").readImage;
const Field = @import("../core/field.zig").Field;
const Setting = @import("../core/game_settings.zig").Setting;
const installer = @import("installer.zig");
const launch_options = @import("../core/options.zig");
const Option = launch_options.Option;
const words = @import("../core/words.zig");
const openreliant = @import("openreliant.zig");

pub const game: Game = .{
    .id = "starlancer",
    .name = "StarLancer",
    .engine = &openreliant.engine,
    .media = &.{ .{ .name = "Disc 1" }, .{ .name = "Disc 2" } },
    .images = "bin;img;iso;nrg;cdi;cue;ccd;sub",
    .inspect = inspect,
    .folder = suggested_folder,
    .room = installer.room,
    .install = installer.install,
    .arguments = arguments,
    .options = &.{ &no_intro, &developer_mode, &others, &original, &no_mods, &mods, &mission },
    .listings = &.{
        .{ .label = "Controllers", .explanation = "The controllers the game sees, and the one it uses.", .arguments = listControllers },
        .{ .label = "Missions", .explanation = "The missions of the game and of the mods, and whether each loads.", .arguments = listMissions },
    },
    .settings = .{ .file = "starlancer.ini", .settings = &settings },
};

/// The file that tells disc 1: the first setup program's cabinet.
const cabinet = "LANCER.CAB";
/// The file that tells disc 2, which no release changes.
const second_archive = "GAME/CD2.HOG";

/// The releases, each known by the size of one file of its disc 1, as OpenReliant's installer knows
/// them (`src/openreliant/install.zig`).
const editions = [_]struct { file: []const u8, size: u64, release: contract.Release }{
    // North America and Europe.
    .{ .file = cabinet, .size = 226_746_308, .release = .{ .name = "English release" } },
    .{ .file = cabinet, .size = 222_899_028, .release = .{ .name = "French release" } },
    .{ .file = cabinet, .size = 226_777_854, .release = .{ .name = "German release" } },
    // Many discs have a setup program, so one of another size tells nothing.
    .{ .file = "SETUP.EXE", .size = 639_042_179, .release = .{ .name = "Russian release by 7 Wolf", .one_medium = true } },
};

/// Which of the game's discs `disc` is, or null when it is another.
fn mediumOf(io: Io, disc: Disc) !?contract.Medium.Found {
    for (&editions) |*edition| {
        if (try disc.sizeOf(io, edition.file) == edition.size) return .{ .medium = 0, .edition = .{ .known = &edition.release } };
    }
    if (try disc.sizeOf(io, cabinet)) |size| return .{ .medium = 0, .edition = .{ .unknown = .{ .file = cabinet, .size = size } } };
    if (try disc.sizeOf(io, second_archive) != null) return .{ .medium = 1, .edition = .untold };
    return null;
}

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

/// The folder OpenReliant's guide installs the game in. It is the one to propose, and is looked at before
/// the others.
const suggested_folder = "StarLancer";

/// Finds the game in the folder `path`, or else in a folder directly in it, as OpenReliant does when
/// it isn't given a folder. OpenReliant doesn't look inside the folder it is given. A folder without
/// the game may hold a disc's files, and a file may be a disc's image.
fn inspect(arena: Allocator, io: Io, path: []const u8, engine: ?[]const u8) contract.InspectError!contract.Inspection {
    var folder = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        error.FileNotFound => .no_folder,
        error.NotDir => inspectFile(arena, io, path, engine),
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
    const medium = mediumOf(io, .{ .folder = folder }) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => .{ .unreadable = err },
    };
    return if (medium) |found| .{ .medium = found } else .{ .missing = file };
}

fn inspectFile(arena: Allocator, io: Io, path: []const u8, engine: ?[]const u8) contract.InspectError!contract.Inspection {
    const files = switch (try readImage(arena, io, path, engine)) {
        .files => |files| files,
        .not => |why| return why,
    };
    const medium = mediumOf(io, .{ .image = files }) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => .{ .unreadable = err },
    };
    return if (medium) |found| .{ .medium = found } else .{ .nothing = .other_disc };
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

const no_intro: Option = kept("no-intro", "Skip the opening movies", "", .{ .toggle = false }, null);
const developer_mode: Option = kept("developer-mode", "Developer mode", "Tools to write mods' scripts, such as a console on F11", .{ .toggle = false }, null);
const others: Option = kept("arguments", "Other arguments", "For OpenReliant, as on its command line. Put double quotes around one that has spaces.", .{ .text = "" }, refuseArguments);

const original: Option = once("original", "Original look and sound", "Without OpenReliant's improvements", .{ .toggle = false }, null);
const no_mods: Option = once("no-mods", "Without mods", "To tell whether a mod is the problem. Wins over the mods named below.", .{ .toggle = false }, null);
const mods: Option = names: {
    var option = once("mods", "Only these mods", "Their names in the mods folder, with commas between, in the order to load them. An archive's ends with .hog.", .{ .text = "" }, refuseMods);
    option.names_mods = true;
    break :names option;
};
const mission: Option = once("mission", "Start a mission", "Its number. 0 is OpenReliant's sandbox.", .{ .text = "" }, refuseMission);

fn kept(id: []const u8, label: []const u8, explanation: []const u8, kind: Field.Kind, refuse: ?*const fn ([]const u8) ?[]const u8) Option {
    return .{ .lasts = .installation, .refuse = refuse, .field = .{
        .id = id,
        .group = launch_options.Lasts.installation.heading(),
        .label = label,
        .explanation = explanation,
        .kind = kind,
    } };
}

fn once(id: []const u8, label: []const u8, explanation: []const u8, kind: Field.Kind, refuse: ?*const fn ([]const u8) ?[]const u8) Option {
    var option = kept(id, label, explanation, kind, refuse);
    option.lasts = .start;
    option.field.group = launch_options.Lasts.start.heading();
    return option;
}

/// The most mods that OpenReliant takes on its command line.
const max_mods = 64;

fn refuseMods(text: []const u8) ?[]const u8 {
    const count = words.names(text).count();
    if (count == 0) return "give at least one name.";
    return if (count > max_mods) std.fmt.comptimePrint("OpenReliant takes {d} mods at most.", .{max_mods}) else null;
}

fn refuseMission(text: []const u8) ?[]const u8 {
    return if (missionNumber(text) == null) "it takes a number, such as 3." else null;
}

fn missionNumber(text: []const u8) ?u16 {
    // The library's reader takes signs and underscores too.
    for (text) |byte| if (!std.ascii.isDigit(byte)) return null;
    return std.fmt.parseInt(u16, text, 10) catch null;
}

fn refuseArguments(text: []const u8) ?[]const u8 {
    return if (words.hasOpenQuote(text)) "a double quote isn't closed." else null;
}

/// The folder comes first, since a first word such as `install` is a command of OpenReliant's. After
/// it comes `--original`, which undoes the options before it.
fn arguments(arena: Allocator, folder: []const u8, chosen: []const launch_options.Chosen) Allocator.Error![]const []const u8 {
    var given: std.ArrayList([]const u8) = .empty;
    try given.append(arena, folder);
    if (launch_options.valueOf(chosen, &original).toggle) try given.append(arena, "--original");
    if (launch_options.valueOf(chosen, &no_intro).toggle) try given.append(arena, "--no-intro");
    if (launch_options.valueOf(chosen, &developer_mode).toggle) try given.append(arena, "--developer-mode");
    const named = launch_options.valueOf(chosen, &mods).text;
    if (launch_options.valueOf(chosen, &no_mods).toggle) {
        try given.append(arena, "--no-mods");
    } else if (named.len > 0) {
        try given.appendSlice(arena, &.{ "--mods", named });
    }
    if (missionNumber(launch_options.valueOf(chosen, &mission).text)) |number| {
        try given.appendSlice(arena, &.{ "--mission", try std.fmt.allocPrint(arena, "{d}", .{number}) });
    }
    const more = words.split(arena, launch_options.valueOf(chosen, &others).text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // `refuseArguments` keeps it out.
        error.OpenQuote => &.{},
    };
    if (more.len > 0) {
        try given.appendSlice(arena, more);
        // OpenReliant plays the last folder it is given, and takes any word for one: a stray word must
        // not start another game than the one shown.
        try given.append(arena, folder);
    }
    return given.items;
}

fn listControllers(arena: Allocator, folder: []const u8) Allocator.Error![]const []const u8 {
    return arena.dupe([]const u8, &.{ "joysticks", folder });
}

fn listMissions(arena: Allocator, folder: []const u8) Allocator.Error![]const []const u8 {
    return arena.dupe([]const u8, &.{ "missions", folder });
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
        const inspection = try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, case.path }), null);
        if (case.installed) |folder| {
            const expected = try std.fs.path.resolve(arena, &.{ root, folder });
            try testing.expectEqualStrings(expected, inspection.installed);
        } else try testing.expectEqualStrings(case.missing.?, inspection.missing);
    }
    try testing.expect(try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, "nowhere" }), null) == .no_folder);
    // A file is read by the engine's tool.
    const file = try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, "whole/language.dll" }), null);
    try testing.expect(file.nothing == .no_engine);
}

test "a disc is known by the files on its image" {
    var tool: stand_in.Program = try .create("sltool");
    defer tool.destroy();
    const arena = tool.arena();
    const engine = try std.fs.path.join(arena, &.{ tool.folder, "openreliant" });
    // Its name says nothing of what it holds.
    const image = try std.fs.path.join(arena, &.{ tool.folder, "holiday.jpg" });
    try tool.tmp.dir.writeFile(testing.io, .{ .sub_path = "holiday.jpg", .data = "made up" });
    const first =
        \\            2000-02-24 12:00  GAME/
        \\     76000  2000-02-24 12:00  GAME/CD1.HOG
        \\ {d}  2000-02-24 12:00  {s}
        \\
    ;
    const Case = struct { list: []const u8, medium: usize = 0, release: ?[]const u8 = null, unknown: ?u64 = null };
    for ([_]Case{
        .{ .list = try std.fmt.allocPrint(arena, first, .{ 226_746_308, "LANCER.CAB" }), .release = "English release" },
        .{ .list = try std.fmt.allocPrint(arena, first, .{ 222_899_028, "lancer.cab" }), .release = "French release" },
        .{ .list = try std.fmt.allocPrint(arena, first, .{ 226_777_854, "LANCER.CAB" }), .release = "German release" },
        .{ .list = try std.fmt.allocPrint(arena, first, .{ 639_042_179, "setup.EXE" }), .release = "Russian release by 7 Wolf" },
        .{ .list = try std.fmt.allocPrint(arena, first, .{ 200_000_000, "LANCER.CAB" }), .unknown = 200_000_000 },
        .{ .list = "     76000  2000-02-24 12:00  GAME/CD2.HOG\n", .medium = 1 },
    }) |case| {
        try tool.reply("play", .{ .stdout = case.list });
        const found = (try game.inspect(arena, testing.io, image, engine)).medium;
        try testing.expectEqual(case.medium, found.medium);
        if (case.release) |name| {
            try testing.expectEqualStrings(name, found.edition.known.name);
            try testing.expectEqual(std.mem.startsWith(u8, name, "Russian"), found.edition.known.one_medium);
        } else if (case.unknown) |size| {
            try testing.expectEqualStrings("LANCER.CAB", found.edition.unknown.file);
            try testing.expectEqual(size, found.edition.unknown.size);
        } else try testing.expect(found.edition == .untold);
    }
    try tool.reply("play", .{ .stdout = "        13  2000-02-24 12:00  SETUP.EXE\n" });
    try testing.expect((try game.inspect(arena, testing.io, image, engine)).nothing == .other_disc);
}

test "a folder can hold a disc's files" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    try makeFiles(&tmp, "one", &.{ "lancer.cab", "setup.exe" });
    try makeFiles(&tmp, "two/game", &.{"cd2.hog"});
    // Images in a folder aren't looked for.
    try makeFiles(&tmp, "images", &.{ "disc 1.iso", "disc 2.iso" });
    // The game that a folder holds comes first.
    try makeFiles(&tmp, "game", &whole_game);
    try makeFiles(&tmp, "game", &.{"lancer.cab"});
    const one = try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, "one" }), null);
    try testing.expectEqual(0, one.medium.medium);
    try testing.expectEqual("made up".len, one.medium.edition.unknown.size);
    const two = try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, "two" }), null);
    try testing.expectEqual(1, two.medium.medium);
    try testing.expect(try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, "images" }), null) == .missing);
    try testing.expect(try game.inspect(arena, testing.io, try std.fs.path.join(arena, &.{ root, "game" }), null) == .installed);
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
    const inspection = try game.inspect(arena, testing.io, try tmp.dir.realPathFileAlloc(testing.io, ".", arena), null);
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
    const given = try game.arguments(memory.allocator(), "C:\\Games\\here", &.{});
    try testing.expectEqual(1, given.len);
    try testing.expectEqualStrings("C:\\Games\\here", given[0]);
}

test "the options chosen become OpenReliant's arguments" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const Set = struct { *const Option, @import("../core/field.zig").Value };
    const on: @import("../core/field.zig").Value = .{ .toggle = true };
    for ([_]struct { []const Set, []const []const u8 }{
        .{ &.{.{ &no_intro, on }}, &.{ "here", "--no-intro" } },
        .{ &.{.{ &developer_mode, on }}, &.{ "here", "--developer-mode" } },
        .{ &.{.{ &no_mods, on }}, &.{ "here", "--no-mods" } },
        .{ &.{.{ &mods, .{ .text = "viper.hog, my mod" } }}, &.{ "here", "--mods", "viper.hog, my mod" } },
        .{ &.{ .{ &mods, .{ .text = "viper.hog" } }, .{ &no_mods, on } }, &.{ "here", "--no-mods" } },
        .{ &.{.{ &mission, .{ .text = "007" } }}, &.{ "here", "--mission", "7" } },
        // Options before `--original` would be lost.
        .{ &.{ .{ &no_intro, on }, .{ &original, on } }, &.{ "here", "--original", "--no-intro" } },
        .{ &.{.{ &others, .{ .text = "--music \"C:\\My Songs\\a.ogg\" stray" } }}, &.{ "here", "--music", "C:\\My Songs\\a.ogg", "stray", "here" } },
    }) |case| {
        const set, const expected = case;
        var chosen: []const launch_options.Chosen = &.{};
        for (set) |one| {
            try testing.expectEqual(null, one[0].refusal(one[1]));
            chosen = try launch_options.with(arena, game.options, chosen, one[0], one[1]);
        }
        try testing.expectEqualDeep(expected, try game.arguments(arena, "here", chosen));
    }
}

fn repeat(comptime part: []const u8, comptime count: usize) []const u8 {
    return @ptrCast(&@as([count][part.len]u8, @splat(part[0..part.len].*)));
}

test "an option refuses what OpenReliant would" {
    for ([_][]const u8{ "x", "-1", "+1", "1_0", "65536", "1.5", "1 2" }) |text| try testing.expect(mission.refusal(.{ .text = text }) != null);
    for ([_][]const u8{ "0", "25", "65535" }) |text| try testing.expectEqual(null, mission.refusal(.{ .text = text }));
    try testing.expect(mods.refusal(.{ .text = " , " }) != null);
    try testing.expect(mods.refusal(.{ .text = repeat("a,", 65) }) != null);
    try testing.expectEqual(null, mods.refusal(.{ .text = repeat("a,", 64) }));
    try testing.expect(others.refusal(.{ .text = "--music \"a b" }) != null);
    try testing.expectEqual(null, others.refusal(.{ .text = "--music \"a b\"" }));
}

test "OpenReliant lists the controllers and the missions of the folder" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    for (game.listings, [_][]const u8{ "joysticks", "missions" }) |asked, command| {
        try testing.expectEqualDeep(@as([]const []const u8, &.{ command, "here" }), try asked.arguments(memory.allocator(), "here"));
    }
}
