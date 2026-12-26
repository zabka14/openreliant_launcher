//! What is on a disc: an image, which `sltool` lists, or a folder that holds the disc's files.
//! `sltool` comes in OpenReliant's archive, beside its program, and knows an image by what it holds,
//! whatever its name.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const contract = @import("../core/game.zig");
const process = @import("../core/process.zig");
const stand_in = @import("../core/stand_in.zig");

const tool = "sltool";

/// The tool reads the disc's folders and none of its files, so it takes a moment, even when the image
/// is on a slow disk that has to wake up first.
const limits: process.Limits = .{ .time = .fromSeconds(60), .output = 16 * 1024 * 1024 };

/// The files that only describe a disc, by their extensions: some hold nothing that tells them from
/// any other file. Turning them into the image they are for starts at `readImage`.
const descriptions = [_][]const u8{ ".cue", ".ccd", ".sub", ".mds" };

pub const Disc = union(enum) {
    image: []const File,
    folder: Io.Dir,

    /// The size in bytes of the file at `path`, which has forward slashes and matches in any case.
    /// Null when the disc has no such file.
    pub fn sizeOf(disc: Disc, io: Io, path: []const u8) !?u64 {
        switch (disc) {
            .image => |files| {
                for (files) |file| if (std.ascii.eqlIgnoreCase(file.path, path)) return file.size;
                return null;
            },
            .folder => |folder| return sizeIn(folder, io, path),
        }
    }
};

/// A file on an image.
pub const File = struct {
    /// With forward slashes.
    path: []const u8,
    size: u64,
};

fn sizeIn(folder: Io.Dir, io: Io, path: []const u8) !?u64 {
    const slash = std.mem.findScalar(u8, path, '/');
    const name = path[0 .. slash orelse path.len];
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        if (!std.ascii.eqlIgnoreCase(entry.name, name)) continue;
        if (slash) |at| {
            var inside = folder.openDir(io, entry.name, .{ .iterate = true }) catch |err| switch (err) {
                error.NotDir => continue,
                else => return err,
            };
            defer inside.close(io);
            if (try sizeIn(inside, io, path[at + 1 ..])) |size| return size;
        } else {
            const stat = try folder.statFile(io, entry.name, .{});
            if (stat.kind == .file) return stat.size;
        }
    }
    return null;
}

/// What `readImage` made of a file.
pub const Answer = union(enum) {
    files: []const File,
    /// The file isn't an image that can be read, for this reason.
    not: contract.Inspection,
};

/// Lists the files on the image at `path` with the tool beside `engine`, the engine's program. What it
/// returns is in `arena`.
pub fn readImage(arena: Allocator, io: Io, path: []const u8, engine: ?[]const u8) contract.InspectError!Answer {
    // The system's own reason says more than the tool's.
    if (Io.Dir.cwd().openFile(io, path, .{})) |file| file.close(io) else |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        error.FileNotFound => return .{ .not = .no_folder },
        else => return .{ .not = .{ .unreadable = err } },
    }
    const program = engine orelse return .{ .not = .{ .nothing = .no_engine } };
    const command = try std.fs.path.join(arena, &.{ std.fs.path.dirname(program) orelse ".", tool ++ comptime builtin.target.exeFileExt() });
    const result = process.run(arena, io, &.{ command, "cd", "ls", path }, limits) catch |err| return switch (err) {
        error.OutOfMemory, error.Canceled => |other| other,
        error.Timeout => .{ .not = .{ .unreadable = error.TookTooLong } },
        // No disc of a game has that many files.
        error.StreamTooLong => .{ .not = .{ .nothing = .other_disc } },
        else => .{ .not = .{ .nothing = .{ .no_tool = .{ .program = command, .err = err } } } },
    };
    if (result.term.success()) return .{ .files = try parse(arena, result.stdout) };

    const why = errorIn(result.stderr);
    const Known = enum { NotADiscImage, NotIso9660, NoDataTrack };
    return .{
        .not = .{
            .nothing = switch (std.meta.stringToEnum(Known, why) orelse return .{ .not = .{ .nothing = .{ .damaged = why } } }) {
                // The second is a file whose size alone could be an image's.
                .NotADiscImage, .NotIso9660 => if (isDescription(path)) .description else .not_image,
                // A disc of music.
                .NoDataTrack => .other_disc,
            },
        },
    };
}

fn isDescription(path: []const u8) bool {
    for (descriptions) |extension| if (std.ascii.eqlIgnoreCase(std.fs.path.extension(path), extension)) return true;
    return false;
}

/// The name of the error that ended the tool, from its standard error.
fn errorIn(errors: []const u8) []const u8 {
    const label = "error: ";
    var lines = std.mem.tokenizeAny(u8, errors, "\r\n");
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, label)) return line[label.len..];
    return "unknown error";
}

/// The files in the tool's list. Each has a line with its size, aligned to the right in 10 columns or
/// more, the time it was made where the disc has one, and its path. A folder's line has no size.
fn parse(arena: Allocator, list: []const u8) Allocator.Error![]const File {
    const size_width = 10;
    const gap = "  ";
    const time_width = "2000-02-24 12:00".len;
    var files: std.ArrayList(File) = .empty;
    var lines = std.mem.tokenizeAny(u8, list, "\r\n");
    while (lines.next()) |line| {
        const start = std.mem.findNone(u8, line, " ") orelse continue;
        if (start >= size_width) continue;
        const end = std.mem.findPos(u8, line, start, gap) orelse continue;
        const size = std.fmt.parseInt(u64, line[start..end], 10) catch continue;
        var path = line[end + gap.len ..];
        const timed = path.len > time_width + gap.len and path[4] == '-' and path[13] == ':' and std.mem.eql(u8, path[time_width..][0..gap.len], gap);
        if (timed) path = path[time_width + gap.len ..];
        try files.append(arena, .{ .path = path, .size = size });
    }
    return files.items;
}

const testing = std.testing;

test parse {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const files = try parse(memory.allocator(),
        \\            2000-02-24 12:00  GAME/
        \\     76000  2000-02-24 12:00  GAME/CD1.HOG
        \\         0  2000-02-24 12:00  A FILE  WITH SPACES.TXT
        \\12345678901  2000-02-24 12:00  LARGE.BIN
        \\        12  default.xbe
        \\something else
        \\
    );
    const expected = [_]File{
        .{ .path = "GAME/CD1.HOG", .size = 76000 },
        .{ .path = "A FILE  WITH SPACES.TXT", .size = 0 },
        .{ .path = "LARGE.BIN", .size = 12_345_678_901 },
        .{ .path = "default.xbe", .size = 12 },
    };
    try testing.expectEqual(expected.len, files.len);
    for (expected, files) |wanted, file| {
        try testing.expectEqualStrings(wanted.path, file.path);
        try testing.expectEqual(wanted.size, file.size);
    }
}

test "what the tool can't list is said for what it is" {
    var program: stand_in.Program = try .create(tool);
    defer program.destroy();
    const arena = program.arena();
    const engine = try std.fs.path.join(arena, &.{ program.folder, "engine" });
    const Case = struct { []const u8, []const u8, std.meta.Tag(contract.Nothing) };
    for ([_]Case{
        .{ "notes.txt", "error: NotADiscImage\n", .not_image },
        .{ "zeros.dat", "error: NotIso9660\n", .not_image },
        .{ "disc.cue", "error: NotADiscImage\n", .description },
        .{ "disc.CCD", "error: NotADiscImage\n", .description },
        // Its size can be that of an image.
        .{ "disc.sub", "error: NotIso9660\n", .description },
        .{ "music.bin", "error: NoDataTrack\n", .other_disc },
        .{ "cut.bin", "error: EndOfImage\n", .damaged },
        .{ "cut.bin", "", .damaged },
    }) |case| {
        const name, const errors, const expected = case;
        try program.reply("play", .{ .stderr = errors, .exit = 1 });
        try program.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = "made up" });
        const path = try std.fs.path.join(arena, &.{ program.folder, name });
        const answer = try readImage(arena, testing.io, path, engine);
        try testing.expectEqual(expected, std.meta.activeTag(answer.not.nothing));
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "cd\nls\n{s}\n", .{path}), try program.arguments());
    }

    const path = try std.fs.path.join(arena, &.{ program.folder, "notes.txt" });
    try testing.expectEqual(.no_engine, std.meta.activeTag((try readImage(arena, testing.io, path, null)).not.nothing));
    const alone = try std.fs.path.join(arena, &.{ program.folder, "elsewhere", "engine" });
    try testing.expectEqual(error.FileNotFound, (try readImage(arena, testing.io, path, alone)).not.nothing.no_tool.err);
    const gone = try std.fs.path.join(arena, &.{ program.folder, "gone.iso" });
    try testing.expect((try readImage(arena, testing.io, gone, engine)).not == .no_folder);
}
