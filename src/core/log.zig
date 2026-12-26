//! The launcher's own log, `launcher.log` in its data folder: a line for each start, download, install and
//! game, and for each problem that the player was told of. It holds the paths and the reasons that those
//! have, and nothing else of the player's. Its oldest lines go when it is full.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const DataFolder = @import("data_folder.zig").DataFolder;
const disk = @import("disk.zig");
const Moment = @import("kept.zig").Moment;
const replaceFile = @import("settings.zig").replaceFile;

/// The size that it never passes, and what is left of it when it would.
const most = 256 * 1024;
const kept_part = most / 2;
/// Of one line, which may repeat what another program said.
const longest_line = 4 * 1024;

pub const Log = struct {
    gpa: Allocator,
    io: Io,
    path: []const u8,

    /// The log of `folder`. `deinit` frees its path.
    pub fn init(gpa: Allocator, io: Io, folder: DataFolder) Allocator.Error!Log {
        return .{ .gpa = gpa, .io = io, .path = try folder.join(gpa, .log) };
    }

    pub fn deinit(log: *Log) void {
        log.gpa.free(log.path);
        log.* = undefined;
    }

    /// Adds `text` after the time. The launcher goes on when that fails.
    pub fn add(log: *const Log, text: []const u8) void {
        log.write(text) catch |err| std.log.warn("can't write the log: {t}", .{err});
    }

    fn write(log: *const Log, given: []const u8) !void {
        var memory: std.heap.ArenaAllocator = .init(log.gpa);
        defer memory.deinit();
        const arena = memory.allocator();
        const text = try arena.dupe(u8, given[0..@min(given.len, longest_line)]);
        // One line each, so that a line always starts with its time.
        for (text) |*byte| if (byte.* == '\n' or byte.* == '\r') {
            byte.* = ' ';
        };
        const line = try std.fmt.allocPrint(arena, "{s}  {s}\n", .{ try Moment.of(.now(log.io, .real)).words(arena), text });
        const cwd = Io.Dir.cwd();
        if (std.fs.path.dirname(log.path)) |folder| try cwd.createDirPath(log.io, folder);
        const size = size: {
            const file = try cwd.createFile(log.io, log.path, .{ .read = true, .truncate = false });
            defer file.close(log.io);
            const size = (try file.stat(log.io)).size;
            if (size + line.len <= most) return file.writePositionalAll(log.io, line, size);
            break :size size;
        };
        // One that something else made larger isn't read.
        const all: []const u8 = if (size > 2 * most) "" else try disk.readFile(log.io, cwd, log.path, arena, .limited(2 * most + 1));
        const tail = all[all.len -| kept_part..];
        const start = if (std.mem.findScalar(u8, tail, '\n')) |end| end + 1 else tail.len;
        try replaceFile(log.io, cwd, log.path, try std.mem.concat(arena, u8, &.{ tail[start..], line }));
    }
};

test Log {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The folder is made with the first line.
    var log: Log = try .init(testing.allocator, testing.io, .{ .path = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path, "data" }) });
    defer log.deinit();
    log.add("first");
    log.add("two\nlines");
    const text = try tmp.dir.readFileAlloc(testing.io, "data/launcher.log", arena, .unlimited);
    try testing.expectEqual(2, std.mem.countScalar(u8, text, '\n'));
    try testing.expect(std.mem.endsWith(u8, text, " UTC  two lines\n"));

    // A full one keeps its last lines, whole.
    const long: [longest_line * 2]u8 = @splat('x');
    for (0..2 * most / longest_line) |_| {
        log.add(&long);
        try testing.expect((try tmp.dir.statFile(testing.io, "data/launcher.log", .{})).size <= most);
    }
    log.add("last");
    const full = try tmp.dir.readFileAlloc(testing.io, "data/launcher.log", arena, .unlimited);
    try testing.expect(full.len > kept_part - 2 * longest_line);
    try testing.expect(std.mem.endsWith(u8, full, "  last\n"));
    var lines = std.mem.tokenizeScalar(u8, full, '\n');
    while (lines.next()) |line| try testing.expect(std.mem.startsWith(u8, line, "20"));
}
