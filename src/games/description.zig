//! The files that only describe a disc, beside the image they are for: which image that is. The tools
//! that copy discs leave them, and the player may pick one in place of the image.
//!
//! They come from the player, so nothing in them is trusted: an image is only looked for in the
//! description's own folder, whatever folder it names.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const disk = @import("../core/disk.zig");
const contract = @import("../core/game.zig");

pub const Kind = enum {
    /// A text that names the files of the disc.
    cue,
    /// CloneCD's description, and its subchannels: the image has the same name.
    ccd,
    sub,
    /// Alcohol's description. Not every image it comes with can be read.
    mds,

    /// By its extension, since some hold nothing that tells them from any other file.
    pub fn of(path: []const u8) ?Kind {
        const extension = std.fs.path.extension(path);
        inline for (@typeInfo(Kind).@"enum".field_names) |name| {
            if (std.ascii.eqlIgnoreCase(extension, "." ++ name)) return @field(Kind, name);
        }
        return null;
    }
};

/// The usual text takes a few kilobytes.
const max_text = 256 * 1024;

/// The image that the file at `path` describes. What it returns is in `arena`.
pub fn imageOf(arena: Allocator, io: Io, path: []const u8, kind: Kind) contract.InspectError!contract.Description {
    return find(arena, io, path, kind) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => |other| other,
        // The player can still choose the image itself.
        else => .none,
    };
}

fn find(arena: Allocator, io: Io, path: []const u8, kind: Kind) !contract.Description {
    const name = std.fs.path.stem(path);
    // An image that was turned into another format since keeps its name.
    const names: []const []const u8 = switch (kind) {
        .cue => &.{dataFile(try disk.readFile(io, Io.Dir.cwd(), path, arena, .limited(max_text))) orelse return .none},
        .ccd, .sub => &.{
            try std.mem.concat(arena, u8, &.{ name, ".img" }),
            try std.mem.concat(arena, u8, &.{ name, ".bin" }),
            try std.mem.concat(arena, u8, &.{ name, ".iso" }),
        },
        .mds => &.{try std.mem.concat(arena, u8, &.{ name, ".mdf" })},
    };
    const parent = std.fs.path.dirname(path) orelse ".";
    var folder = try Io.Dir.cwd().openDir(io, parent, .{ .iterate = true });
    defer folder.close(io);
    for (names) |wanted| {
        if (try fileIn(arena, io, folder, wanted)) |file| return .{ .image = try std.fs.path.join(arena, &.{ parent, file }) };
    }
    return .{ .missing = try std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(names[0])}) };
}

/// What stands between the words of a line.
const blank = " \t";

/// The name of the first file of data in the `.cue` that holds `text`, without the folder it gives:
/// that one is often on the machine that made the `.cue`. Null when it names none.
fn dataFile(text: []const u8) ?[]const u8 {
    const byte_order_mark = "\u{FEFF}";
    // The last file named, and whether the lines after it gave it tracks: all music, so far.
    var file: ?[]const u8 = null;
    var has_tracks = false;
    var lines = std.mem.tokenizeAny(u8, std.mem.cutPrefix(u8, text, byte_order_mark) orelse text, "\r\n");
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, blank);
        const command = words.next() orelse continue;
        if (std.ascii.eqlIgnoreCase(command, "FILE")) {
            // Nothing says that a file without tracks is one of music.
            if (file != null and !has_tracks) return file;
            file = fileName(std.mem.trim(u8, words.rest(), blank));
            has_tracks = false;
        } else if (std.ascii.eqlIgnoreCase(command, "TRACK")) {
            _ = words.next(); // Its number.
            const is_music = std.ascii.eqlIgnoreCase(words.next() orelse "", "AUDIO");
            if (file != null and !is_music) return file;
            has_tracks = true;
        }
    }
    return if (has_tracks) null else file;
}

/// The name in what follows `FILE` on its line, unless it is a file of sound: the name, in quotes when
/// the program that wrote it put them, and the type.
fn fileName(rest: []const u8) ?[]const u8 {
    var name = rest;
    var kind: []const u8 = "";
    if (std.mem.cutPrefix(u8, rest, "\"")) |quoted| {
        name, kind = std.mem.cutScalar(u8, quoted, '"') orelse return null;
        kind = std.mem.trim(u8, kind, blank);
    } else if (std.mem.findLastAny(u8, rest, blank)) |at| {
        // A name can have spaces, and be there without a type.
        if (isOneOf(rest[at + 1 ..], &(data_types ++ sound_types))) {
            name = std.mem.trimEnd(u8, rest[0..at], blank);
            kind = rest[at + 1 ..];
        }
    }
    if (isOneOf(kind, &sound_types)) return null;
    // Of any system.
    if (std.mem.findLastAny(u8, name, "/\\")) |at| name = name[at + 1 ..];
    if (name.len == 0 or name.len > Io.Dir.max_name_bytes) return null;
    for (name) |character| if (std.ascii.isControl(character)) return null;
    return name;
}

const data_types = [_][]const u8{ "BINARY", "MOTOROLA" };
const sound_types = [_][]const u8{ "WAVE", "MP3", "AIFF" };

fn isOneOf(word: []const u8, words: []const []const u8) bool {
    for (words) |other| if (std.ascii.eqlIgnoreCase(word, other)) return true;
    return false;
}

/// How well the name of a file fits the one looked for, from the least.
const Fit = enum { none, encoding, case, exact };

/// The name of the file in `folder` that fits `wanted` best. Null when there is none, or when two fit
/// as well: taking the wrong one is worse than asking.
fn fileIn(arena: Allocator, io: Io, folder: Io.Dir, wanted: []const u8) !?[]const u8 {
    var best: Fit = .none;
    var found: ?[]const u8 = null;
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        const fit = fitOf(entry.name, wanted);
        if (fit == .none or @backingInt(fit) < @backingInt(best)) continue;
        // A link counts as what it leads to.
        const stat = folder.statFile(io, entry.name, .{}) catch |err| switch (err) {
            error.Canceled => |canceled| return canceled,
            else => continue,
        };
        if (stat.kind != .file) continue;
        found = if (fit == best) null else try arena.dupe(u8, entry.name);
        best = fit;
    }
    return found;
}

/// Old programs wrote a `.cue` in the encoding of their system, which it doesn't name. In those of
/// Europe a letter outside ASCII takes one byte, so any such letter fits it.
fn fitOf(name: []const u8, wanted: []const u8) Fit {
    if (std.mem.eql(u8, name, wanted)) return .exact;
    if (std.ascii.eqlIgnoreCase(name, wanted)) return .case;
    if (std.unicode.utf8ValidateSlice(wanted)) return .none;
    var letters = (std.unicode.Utf8View.init(name) catch return .none).iterator();
    for (wanted) |byte| {
        const letter = letters.nextCodepoint() orelse return .none;
        const ascii: ?u8 = if (letter <= std.math.maxInt(u7)) @intCast(letter) else null;
        const fits = if (ascii) |character| std.ascii.toLower(character) == std.ascii.toLower(byte) else !std.ascii.isAscii(byte);
        if (!fits) return .none;
    }
    return if (letters.nextCodepoint() == null) .encoding else .none;
}

const testing = std.testing;

/// A folder with the files `files`, for one test.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,

    fn init(files: []const []const u8) !Fixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        for (files) |name| try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = "made up" });
        return .{ .memory = .init(testing.allocator), .tmp = tmp };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    /// What the file `name` describes, with the image's name alone.
    fn describe(fixture: *Fixture, name: []const u8) !contract.Description {
        const arena = fixture.memory.allocator();
        const folder = try fixture.tmp.dir.realPathFileAlloc(testing.io, ".", arena);
        const found = try imageOf(arena, testing.io, try std.fs.path.join(arena, &.{ folder, name }), Kind.of(name).?);
        if (found != .image) return found;
        try testing.expectEqualStrings(folder, std.fs.path.dirname(found.image).?);
        return .{ .image = std.fs.path.basename(found.image) };
    }

    /// What a `.cue` that holds `text` describes.
    fn cue(fixture: *Fixture, text: []const u8) !contract.Description {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "disc.cue", .data = text });
        return fixture.describe("disc.cue");
    }
};

test "a .cue leads to the first data file it names" {
    var fixture: Fixture = try .init(&.{ "game.bin", "My Disc.bin", "music.wav", "music.bin" });
    defer fixture.deinit();
    for ([_]struct { []const u8, []const u8 }{
        .{ "FILE \"game.bin\" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n", "game.bin" },
        .{ "\xEF\xBB\xBFFILE \"My Disc.bin\" BINARY\r\n  TRACK 01 MODE1/2352\r\n", "My Disc.bin" },
        .{ "REM made up\n\tfile game.bin binary\n", "game.bin" },
        .{ "FILE My Disc.bin BINARY\n", "My Disc.bin" },
        // Some lines have no type.
        .{ "FILE My Disc.bin", "My Disc.bin" },
        .{ "FILE \"game.bin\"", "game.bin" },
        // In any case, on every system.
        .{ "FILE \"GAME.BIN\" BINARY\n", "game.bin" },
        // Music in its own files comes with a data file, in any order.
        .{ "FILE \"music.wav\" WAVE\n  TRACK 01 AUDIO\nFILE \"game.bin\" BINARY\n  TRACK 02 MODE1/2352\n", "game.bin" },
        .{ "FILE \"a.mp3\" MP3\nFILE \"b.aiff\" AIFF\nFILE \"game.bin\" BINARY\n", "game.bin" },
        // Music can be in a file of the same type as the data.
        .{ "FILE \"music.bin\" BINARY\n  TRACK 01 AUDIO\nFILE \"game.bin\" BINARY\n  TRACK 02 MODE1/2352\n", "game.bin" },
        .{ "FILE \"game.bin\" BINARY\n  TRACK 01 MODE1/2352\nFILE \"music.bin\" BINARY\n  TRACK 02 AUDIO\n", "game.bin" },
    }) |case| {
        errdefer std.debug.print("in: {s}\n", .{case[0]});
        try testing.expectEqualStrings(case[1], (try fixture.cue(case[0])).image);
    }
}

test "a .cue leads to no file outside its folder" {
    var fixture: Fixture = try .init(&.{"game.bin"});
    defer fixture.deinit();
    try fixture.tmp.dir.createDirPath(testing.io, "inside/folder.bin");
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "inside/other.bin", .data = "made up" });
    // From another machine, or where the disc was copied: the file beside the .cue counts.
    for ([_][]const u8{
        "FILE \"C:\\Users\\someone\\game.bin\" BINARY\n",
        "FILE \"/home/someone/game.bin\" BINARY\n",
        "FILE \"..\\elsewhere/game.bin\" BINARY\n",
    }) |text| try testing.expectEqualStrings("game.bin", (try fixture.cue(text)).image);
    // Both are there, but not beside this one.
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "inside/disc.cue", .data = "FILE \"..\\game.bin\" BINARY\n" });
    try testing.expectEqualStrings("game.bin", (try fixture.describe("inside/disc.cue")).missing);
    try testing.expectEqualStrings("other.bin", (try fixture.cue("FILE \"inside/other.bin\" BINARY\n")).missing);
    // A folder isn't an image.
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "inside/disc.cue", .data = "FILE folder.bin BINARY\n" });
    try testing.expectEqualStrings("folder.bin", (try fixture.describe("inside/disc.cue")).missing);
}

test "a .cue in an old encoding leads to its file" {
    var fixture: Fixture = try .init(&.{ "Français 1.bin", "Français 2.bin", "Диск.bin", "Dés.bin", "Dos.bin", "Dís.bin" });
    defer fixture.deinit();
    try testing.expectEqualStrings("Français 2.bin", (try fixture.cue("FILE \"Français 2.bin\" BINARY\n")).image);
    // In Windows-1252, then in Windows-1251.
    try testing.expectEqualStrings("Français 2.bin", (try fixture.cue("FILE \"Fran\xE7ais 2.BIN\" BINARY\n")).image);
    try testing.expectEqualStrings("Диск.bin", (try fixture.cue("FILE \"\xC4\xE8\xF1\xEA.bin\" BINARY\n")).image);
    // Two files could be the one, so none is taken. The name is made one that can be shown.
    try testing.expectEqualStrings("D\u{FFFD}s.bin", (try fixture.cue("FILE \"D\xE9s.bin\" BINARY\n")).missing);
}

test "a .cue that names no data file leads nowhere" {
    var fixture: Fixture = try .init(&.{"game.bin"});
    defer fixture.deinit();
    for ([_][]const u8{
        "",
        "REM FILE \"game.bin\" BINARY\n",
        "FILE\nFILENAME game.bin BINARY\n",
        "FILE \"\" BINARY\n",
        "FILE \"C:\\\" BINARY\n",
        "FILE \"game.bin BINARY\n",
        "FILE \"game\x00.bin\" BINARY\n",
        "FILE \"game.wav\" WAVE\n  TRACK 01 AUDIO\n",
        "FILE \"game.bin\" BINARY\n  TRACK 01 AUDIO\n",
        "FILE \"" ++ @as([5000]u8, @splat('a')) ++ "\" BINARY\n",
        // Larger than any .cue.
        "FILE \"game.bin\" BINARY\n" ++ @as([max_text]u8, @splat(' ')),
    }) |text| {
        errdefer std.debug.print("in: {s}\n", .{text[0..@min(text.len, 60)]});
        try testing.expectEqual(.none, std.meta.activeTag(try fixture.cue(text)));
    }
}

test "the other descriptions lead to the image of the same name" {
    var fixture: Fixture = try .init(&.{ "disc 1.ccd", "disc 1.SUB", "disc 1.Img", "disc 2.img", "disc 2.mds", "DISC 2.MDF", "disc 3.sub", "disc 3.bin", "alone.ccd", "alone.mds" });
    defer fixture.deinit();
    for ([_]struct { []const u8, []const u8 }{
        .{ "disc 1.ccd", "disc 1.Img" },
        .{ "disc 1.SUB", "disc 1.Img" },
        .{ "disc 2.mds", "DISC 2.MDF" },
        // Turned into another format since.
        .{ "disc 3.sub", "disc 3.bin" },
    }) |case| try testing.expectEqualStrings(case[1], (try fixture.describe(case[0])).image);
    try testing.expectEqualStrings("alone.img", (try fixture.describe("alone.ccd")).missing);
    try testing.expectEqualStrings("alone.mdf", (try fixture.describe("alone.mds")).missing);
}
