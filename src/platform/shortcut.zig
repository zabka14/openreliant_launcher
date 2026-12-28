//! A shortcut that starts a program with its arguments, in the form each system takes for one on the
//! desktop: a Shell Link (`.lnk`) on Windows, a desktop entry (`.desktop`) on Linux, and on macOS a
//! small application bundle (`.app`) whose program starts the one it is for. None needs an
//! administrator's rights, and each is made by hand: no other program is run to make it.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const System = enum { windows, linux, macos };

/// The system the launcher runs on, or null where it makes no shortcut.
pub const host: ?System = switch (builtin.os.tag) {
    .windows => .windows,
    .linux => .linux,
    .macos => .macos,
    else => null,
};

pub const Link = struct {
    /// What the shortcut is called, without its extension: the name the desktop shows.
    name: []const u8,
    /// The full path of the program it starts.
    program: []const u8,
    /// What the program is started with. Words with no spaces or quotes in them.
    arguments: []const []const u8,
};

/// The name of the shortcut's file for `link` on `system`.
pub fn fileName(arena: Allocator, system: System, name: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{s}{s}", .{ name, switch (system) {
        .windows => ".lnk",
        .linux => ".desktop",
        .macos => ".app",
    } });
}

/// Makes the shortcut at `path`, the full path of its file. Something there already stays as it is,
/// and the call fails with `error.PathAlreadyExists`.
pub fn make(arena: Allocator, io: Io, system: System, path: []const u8, link: Link) !void {
    const cwd = Io.Dir.cwd();
    switch (system) {
        .windows => try writeNew(io, cwd, path, try shellLink(arena, link), .default_file),
        .linux => try writeNew(io, cwd, path, try desktopEntry(arena, link), .executable_file),
        .macos => {
            // The bundle is made whole beside its place, then put there, so that a stop leaves no half.
            try cwd.createDir(io, path, .default_dir);
            errdefer cwd.deleteTree(io, path) catch {};
            const contents = try std.fs.path.join(arena, &.{ path, "Contents" });
            try cwd.createDirPath(io, try std.fs.path.join(arena, &.{ contents, "MacOS" }));
            try writeNew(io, cwd, try std.fs.path.join(arena, &.{ contents, "Info.plist" }), try propertyList(arena, link), .default_file);
            try writeNew(io, cwd, try std.fs.path.join(arena, &.{ contents, "MacOS", bundle_program }), try script(arena, link), .executable_file);
        },
    }
}

/// How many names a shortcut tries: its own, then the same with 2, 3 and so on after it.
pub const name_count = 9;

pub const PlaceError = Allocator.Error || error{ NameTaken, Unwritable };

/// Makes the shortcut in `folder`, called `link.name` or the first of "name 2", "name 3"... that is
/// free, and gives the path of its file. A shortcut there that is the same as this one is taken as it
/// is, so that a second install doesn't add a second shortcut.
pub fn place(arena: Allocator, io: Io, system: System, folder: []const u8, link: Link) PlaceError![]const u8 {
    for (1..name_count + 1) |number| {
        const name = if (number == 1) link.name else try std.fmt.allocPrint(arena, "{s} {d}", .{ link.name, number });
        const path = try std.fs.path.join(arena, &.{ folder, try fileName(arena, system, name) });
        make(arena, io, system, path, link) catch |err| switch (err) {
            error.PathAlreadyExists => if (isSame(arena, io, system, path, link) catch |same_err| switch (same_err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidWtf8, error.PathTooLong => return error.Unwritable,
            }) return path else continue,
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.Unwritable,
        };
        return path;
    }
    return error.NameTaken;
}

/// Takes away the shortcut that `place` gave. What can't be removed stays.
pub fn remove(io: Io, system: System, path: []const u8) void {
    const cwd = Io.Dir.cwd();
    switch (system) {
        .windows, .linux => cwd.deleteFile(io, path) catch {},
        .macos => cwd.deleteTree(io, path) catch {},
    }
}

/// Whether the shortcut at `path` is the one `make` would write there.
fn isSame(arena: Allocator, io: Io, system: System, path: []const u8, link: Link) LinkError!bool {
    const file, const expected = switch (system) {
        .windows => .{ path, try shellLink(arena, link) },
        .linux => .{ path, try desktopEntry(arena, link) },
        .macos => .{ try std.fs.path.join(arena, &.{ path, "Contents", "MacOS", bundle_program }), try script(arena, link) },
    };
    const found = Io.Dir.cwd().readFileAlloc(io, file, arena, .limited(expected.len + 1)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    return std.mem.eql(u8, found, expected);
}

const Mode = enum { default_file, executable_file };

/// Writes `data` to a file that must not be there yet.
fn writeNew(io: Io, dir: Io.Dir, path: []const u8, data: []const u8, mode: Mode) !void {
    const file = try dir.createFile(io, path, .{
        .exclusive = true,
        .permissions = switch (mode) {
            .default_file => .default_file,
            .executable_file => .executable_file,
        },
    });
    defer file.close(io);
    errdefer dir.deleteFile(io, path) catch {};
    try file.writeStreamingAll(io, data);
}

// Windows: the Shell Link format ([MS-SHLLINK]). The link says where its program is with a LinkInfo
// that holds its local path, in the system's code page and in UTF-16, and has its working folder, its
// arguments and its icon as strings. The shell doesn't start a link whose only target is the LinkInfo, so
// the path is in an EnvironmentVariableDataBlock too, which it reads.

const header_size = 0x4c;
/// 00021401-0000-0000-C000-000000000046.
const link_class = [16]u8{ 0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 };

const LinkFlags = packed struct(u32) {
    has_link_target_id_list: bool = false,
    has_link_info: bool = false,
    has_name: bool = false,
    has_relative_path: bool = false,
    has_working_dir: bool = false,
    has_arguments: bool = false,
    has_icon_location: bool = false,
    is_unicode: bool = false,
    force_no_link_info: bool = false,
    has_exp_string: bool = false,
    rest: u22 = 0,
};

const file_attribute_normal = 0x80;
/// The window as the program opens it.
const show_normal = 1;
/// The size of a LinkInfo header that has the offsets of its Unicode strings.
const link_info_header_size = 0x24;
const volume_id_and_local_base_path = 1;
/// A volume ID of a fixed disk, with no label: its size, its kind, its serial number and the offset of
/// the label, then the label's end.
const volume_id_size = 0x11;
const drive_fixed = 3;
/// The EnvironmentVariableDataBlock: its size and signature, and the room for each form of its path.
const environment_block_size = 0x314;
const environment_signature = 0xa0000001;
const path_room = 260;

/// A path that isn't WTF-8 has no UTF-16 form for the link, and one of `path_room` characters or more
/// doesn't fit in it.
pub const LinkError = Allocator.Error || error{ InvalidWtf8, PathTooLong };

/// The bytes of a `.lnk` file for `link`.
pub fn shellLink(arena: Allocator, link: Link) LinkError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    const flags: LinkFlags = .{ .has_link_info = true, .has_working_dir = true, .has_arguments = link.arguments.len > 0, .has_icon_location = true, .is_unicode = true, .has_exp_string = true };

    try put(arena, &out, u32, header_size);
    try out.appendSlice(arena, &link_class);
    try put(arena, &out, u32, @bitCast(flags));
    try put(arena, &out, u32, file_attribute_normal);
    // The times and the size of the program, which Windows reads from the program itself.
    try out.appendNTimes(arena, 0, 3 * 8 + 4);
    try put(arena, &out, u32, 0); // Icon index.
    try put(arena, &out, u32, show_normal);
    try out.appendNTimes(arena, 0, 2 + 2 + 4 + 4); // Hot key and reserved.
    std.debug.assert(out.items.len == header_size);

    // LinkInfo.
    const ansi = try codePage(arena, link.program);
    const wide = try std.unicode.wtf8ToWtf16LeAlloc(arena, link.program);
    if (wide.len >= path_room or ansi.len >= path_room) return error.PathTooLong;
    const volume_at = link_info_header_size;
    const base_at = volume_at + volume_id_size;
    const suffix_at = base_at + ansi.len + 1;
    const base_wide_at = suffix_at + 1;
    const suffix_wide_at = base_wide_at + (wide.len + 1) * 2;
    const info_size = suffix_wide_at + 2;
    try put(arena, &out, u32, @intCast(info_size));
    try put(arena, &out, u32, link_info_header_size);
    try put(arena, &out, u32, volume_id_and_local_base_path);
    try put(arena, &out, u32, volume_at);
    try put(arena, &out, u32, @intCast(base_at));
    try put(arena, &out, u32, 0); // No network share.
    try put(arena, &out, u32, @intCast(suffix_at));
    try put(arena, &out, u32, @intCast(base_wide_at));
    try put(arena, &out, u32, @intCast(suffix_wide_at));
    try put(arena, &out, u32, volume_id_size);
    try put(arena, &out, u32, drive_fixed);
    try put(arena, &out, u32, 0); // Serial number.
    try put(arena, &out, u32, 0x10); // Label's offset.
    try out.append(arena, 0); // The label, empty.
    try out.appendSlice(arena, ansi);
    try out.append(arena, 0);
    try out.append(arena, 0); // The common path suffix, empty.
    for (wide) |unit| try put(arena, &out, u16, unit);
    try put(arena, &out, u16, 0);
    try put(arena, &out, u16, 0);

    // The strings: the working folder, the arguments and the icon.
    // A path of Windows, whatever system the tests run on.
    try putString(arena, &out, std.fs.path.dirnameWindows(link.program) orelse "");
    if (flags.has_arguments) try putString(arena, &out, try std.mem.join(arena, " ", link.arguments));
    try putString(arena, &out, link.program);

    // The program's path again, in the block that the shell reads it from where the LinkInfo doesn't do.
    try put(arena, &out, u32, environment_block_size);
    try put(arena, &out, u32, environment_signature);
    const ansi_target = try out.addManyAsSlice(arena, path_room);
    @memset(ansi_target, 0);
    @memcpy(ansi_target[0..ansi.len], ansi);
    for (0..path_room) |index| try put(arena, &out, u16, if (index < wide.len) wide[index] else 0);
    try put(arena, &out, u32, 0); // The terminal block.
    return out.items;
}

fn put(arena: Allocator, out: *std.ArrayList(u8), comptime T: type, value: T) Allocator.Error!void {
    var bytes: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, .little);
    try out.appendSlice(arena, &bytes);
}

/// A string of the link's string data: its length in UTF-16 units, then the units.
fn putString(arena: Allocator, out: *std.ArrayList(u8), text: []const u8) LinkError!void {
    const wide = try std.unicode.wtf8ToWtf16LeAlloc(arena, text);
    try put(arena, out, u16, @intCast(wide.len));
    for (wide) |unit| try put(arena, out, u16, unit);
}

/// The path in the system's code page, as far as it can say: a character outside ASCII becomes `?`.
/// Windows takes the UTF-16 path where there is one.
fn codePage(arena: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var view = std.unicode.Wtf8View.initUnchecked(text).iterator();
    while (view.nextCodepoint()) |point| try out.append(arena, if (point < 0x80) @intCast(point) else '?');
    return out.items;
}

// Linux: a desktop entry, as the Desktop Entry Specification has it.

/// The text of a `.desktop` file for `link`.
pub fn desktopEntry(arena: Allocator, link: Link) Allocator.Error![]u8 {
    var command: std.ArrayList(u8) = .empty;
    try quoteExec(arena, &command, link.program);
    for (link.arguments) |argument| {
        try command.append(arena, ' ');
        try quoteExec(arena, &command, argument);
    }
    return std.fmt.allocPrint(arena,
        \\[Desktop Entry]
        \\Type=Application
        \\Version=1.0
        \\Name={s}
        \\Exec={s}
        \\Path={s}
        \\Terminal=false
        \\
    , .{ try escapeValue(arena, link.name), try escapeValue(arena, command.items), try escapeValue(arena, std.fs.path.dirname(link.program) orelse "") });
}

/// An argument of `Exec`, in double quotes, with the characters that the specification reserves there
/// escaped, and `%` doubled.
fn quoteExec(arena: Allocator, out: *std.ArrayList(u8), argument: []const u8) Allocator.Error!void {
    try out.append(arena, '"');
    for (argument) |character| switch (character) {
        '"', '`', '$', '\\' => try out.appendSlice(arena, &.{ '\\', character }),
        '%' => try out.appendSlice(arena, "%%"),
        else => try out.append(arena, character),
    };
    try out.append(arena, '"');
}

/// A value of the file, whose backslashes and line ends are escaped.
fn escapeValue(arena: Allocator, value: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (value) |character| switch (character) {
        '\\' => try out.appendSlice(arena, "\\\\"),
        '\n' => try out.appendSlice(arena, "\\n"),
        '\r' => try out.appendSlice(arena, "\\r"),
        '\t' => try out.appendSlice(arena, "\\t"),
        else => try out.append(arena, character),
    };
    return out.items;
}

// macOS: a bundle whose program is a script that starts the launcher. The Finder shows it with the
// name of its folder.

const bundle_program = "start";

fn propertyList(arena: Allocator, link: Link) Allocator.Error![]u8 {
    return std.fmt.allocPrint(arena,
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        \\<plist version="1.0">
        \\<dict>
        \\  <key>CFBundleName</key>
        \\  <string>{s}</string>
        \\  <key>CFBundleExecutable</key>
        \\  <string>{s}</string>
        \\  <key>CFBundlePackageType</key>
        \\  <string>APPL</string>
        \\</dict>
        \\</plist>
        \\
    , .{ try escapeXml(arena, link.name), bundle_program });
}

fn escapeXml(arena: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |character| switch (character) {
        '&' => try out.appendSlice(arena, "&amp;"),
        '<' => try out.appendSlice(arena, "&lt;"),
        '>' => try out.appendSlice(arena, "&gt;"),
        else => try out.append(arena, character),
    };
    return out.items;
}

/// The bundle's program: a shell script that becomes the launcher.
fn script(arena: Allocator, link: Link) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "#!/bin/sh\nexec ");
    try quoteShell(arena, &out, link.program);
    for (link.arguments) |argument| {
        try out.append(arena, ' ');
        try quoteShell(arena, &out, argument);
    }
    try out.append(arena, '\n');
    return out.items;
}

/// A word in single quotes, where a single quote ends the quotes, is escaped and opens them again.
fn quoteShell(arena: Allocator, out: *std.ArrayList(u8), word: []const u8) Allocator.Error!void {
    try out.append(arena, '\'');
    for (word) |character| {
        if (character == '\'') try out.appendSlice(arena, "'\\''") else try out.append(arena, character);
    }
    try out.append(arena, '\'');
}

const testing = std.testing;

test fileName {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectEqualStrings("Game.lnk", try fileName(arena, .windows, "Game"));
    try testing.expectEqualStrings("Game.desktop", try fileName(arena, .linux, "Game"));
    try testing.expectEqualStrings("Game.app", try fileName(arena, .macos, "Game"));
}

test "a shell link says where its program is, and how it starts" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const bytes = try shellLink(arena, .{ .name = "Game", .program = "C:\\Tools\\l\xc3\xa9.exe", .arguments = &.{"--play"} });

    // The header.
    try testing.expectEqual(header_size, std.mem.readInt(u32, bytes[0..4], .little));
    try testing.expectEqualSlices(u8, &link_class, bytes[4..20]);
    const flags: LinkFlags = @bitCast(std.mem.readInt(u32, bytes[20..24], .little));
    try testing.expect(flags.has_link_info and flags.has_working_dir and flags.has_arguments and flags.has_icon_location and flags.is_unicode and flags.has_exp_string);
    try testing.expect(!flags.has_link_target_id_list and !flags.has_name and !flags.has_relative_path);
    try testing.expectEqual(show_normal, std.mem.readInt(u32, bytes[60..64], .little));

    // The LinkInfo, with the path in both forms.
    const info = bytes[header_size..];
    const info_size = std.mem.readInt(u32, info[0..4], .little);
    try testing.expectEqual(link_info_header_size, std.mem.readInt(u32, info[4..8], .little));
    try testing.expectEqual(volume_id_and_local_base_path, std.mem.readInt(u32, info[8..12], .little));
    const volume = info[std.mem.readInt(u32, info[12..16], .little)..];
    try testing.expectEqual(volume_id_size, std.mem.readInt(u32, volume[0..4], .little));
    try testing.expectEqual(drive_fixed, std.mem.readInt(u32, volume[4..8], .little));
    const base = info[std.mem.readInt(u32, info[16..20], .little)..];
    try testing.expectEqualStrings("C:\\Tools\\l?.exe", std.mem.sliceTo(base, 0));
    const wide_at = std.mem.readInt(u32, info[28..32], .little);
    const path_wide = try std.unicode.utf8ToUtf16LeAlloc(arena, "C:\\Tools\\l\xc3\xa9.exe");
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(path_wide), info[wide_at..][0 .. path_wide.len * 2]);

    // The strings, then the terminal block.
    var rest = info[info_size..];
    for ([_][]const u8{ "C:\\Tools", "--play", "C:\\Tools\\l\xc3\xa9.exe" }) |expected| {
        const count = std.mem.readInt(u16, rest[0..2], .little);
        const want = try std.unicode.utf8ToUtf16LeAlloc(arena, expected);
        try testing.expectEqual(want.len, count);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(want), rest[2..][0 .. count * 2]);
        rest = rest[2 + count * 2 ..];
    }
    // The block with the path, then the terminal block.
    try testing.expectEqual(environment_block_size, std.mem.readInt(u32, rest[0..4], .little));
    try testing.expectEqual(environment_signature, std.mem.readInt(u32, rest[4..8], .little));
    try testing.expectEqualStrings("C:\\Tools\\l?.exe", std.mem.sliceTo(rest[8..][0..path_room], 0));
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(path_wide), rest[8 + path_room ..][0 .. path_wide.len * 2]);
    try testing.expectEqual(0, rest[8 + path_room + path_wide.len * 2]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, rest[environment_block_size..]);

    const long = try arena.alloc(u8, path_room);
    @memset(long, 'a');
    try testing.expectError(error.PathTooLong, shellLink(arena, .{ .name = "Game", .program = long, .arguments = &.{} }));
}

test "a desktop entry quotes what it starts" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const text = try desktopEntry(memory.allocator(), .{ .name = "A Game", .program = "/home/a b/100% \"x\"/launcher", .arguments = &.{"--play"} });
    try testing.expectEqualStrings(
        \\[Desktop Entry]
        \\Type=Application
        \\Version=1.0
        \\Name=A Game
        \\Exec="/home/a b/100%% \\"x\\"/launcher" "--play"
        \\Path=/home/a b/100% "x"
        \\Terminal=false
        \\
    , text);
}

test "a bundle's program starts the launcher with its arguments" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectEqualStrings("#!/bin/sh\nexec '/Apps/it'\\''s/launcher' '--play'\n", try script(arena, .{ .name = "G", .program = "/Apps/it's/launcher", .arguments = &.{"--play"} }));
    try testing.expect(std.mem.indexOf(u8, try propertyList(arena, .{ .name = "A & B", .program = "/x", .arguments = &.{} }), "<string>A &amp; B</string>") != null);
}

test "a shortcut is made where nothing is, and never in place of something" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const link: Link = .{ .name = "Game", .program = "/somewhere/launcher", .arguments = &.{"--play"} };
    for ([_]System{ .windows, .linux, .macos }) |system| {
        const path = try std.fs.path.join(arena, &.{ root, try fileName(arena, system, "Game") });
        try make(arena, testing.io, system, path, link);
        try testing.expectError(error.PathAlreadyExists, make(arena, testing.io, system, path, link));
    }
    try testing.expectEqualStrings(try desktopEntry(arena, link), try tmp.dir.readFileAlloc(testing.io, "Game.desktop", arena, .unlimited));
    try testing.expectEqualStrings(try script(arena, link), try tmp.dir.readFileAlloc(testing.io, "Game.app/Contents/MacOS/start", arena, .unlimited));
}

test "a shortcut takes the next name when another file has its own, and keeps one that is the same" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "Game.desktop", .data = "the player's own" });
    const link: Link = .{ .name = "Game", .program = "/somewhere/launcher", .arguments = &.{"--play"} };

    const made = try place(arena, testing.io, .linux, root, link);
    try testing.expectEqualStrings("Game 2.desktop", std.fs.path.basename(made));
    try testing.expectEqualStrings(made, try place(arena, testing.io, .linux, root, link));
    remove(testing.io, .linux, made);
    try testing.expectEqualStrings("the player's own", try tmp.dir.readFileAlloc(testing.io, "Game.desktop", arena, .unlimited));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "Game 2.desktop", .{}));

    for (2..name_count + 1) |number| try tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "Game {d}.desktop", .{number}), .data = "" });
    try testing.expectError(error.NameTaken, place(arena, testing.io, .linux, root, link));
}
