//! Archives built by hand, for the tests of what reads them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;
const Crc32 = std.hash.Crc32;

const archive = @import("archive.zig");
const Target = @import("releases.zig").Target;

/// What an archive holds, as its bytes say it: nothing checks that a name is safe.
pub const Entry = struct {
    /// A folder's ends with a slash.
    name: []const u8,
    data: []const u8 = "",
    executable: bool = false,
    /// What a symbolic link points at. Only a tar holds one.
    link: ?[]const u8 = null,
};

pub fn make(arena: Allocator, kind: archive.Kind, entries: []const Entry) ![]u8 {
    return switch (kind) {
        .zip => zip(arena, entries),
        .tar_gz => tarGz(arena, entries),
    };
}

fn tarGz(arena: Allocator, entries: []const Entry) ![]u8 {
    var tarred: std.Io.Writer.Allocating = .init(arena);
    var writer: std.tar.Writer = .{ .underlying_writer = &tarred.writer };
    for (entries) |entry| {
        const options: std.tar.Writer.Options = .{ .mode = if (entry.executable) 0o755 else 0o644 };
        if (entry.link) |target| {
            try writer.writeLink(entry.name, target, options);
        } else if (std.mem.endsWith(u8, entry.name, "/")) {
            try writer.writeDir(entry.name, options);
        } else try writer.writeFileBytes(entry.name, entry.data, options);
    }
    try writer.finishPedantically();
    return compress(arena, .gzip, tarred.written());
}

/// A header of a tar as its bytes say it, for what no writer would write.
pub const TarHeader = struct {
    name: []const u8 = "",
    kind: u8 = '0',
    /// The field of the size: digits in base 8, or 0x80 and a binary number.
    size: [12]u8 = @splat('0'),
    data: []const u8 = "",
};

/// A `.tar.gz` of these headers, each followed by its data.
pub fn tarOf(arena: Allocator, headers: []const TarHeader) ![]u8 {
    const block_size = 512;
    var tarred: std.ArrayList(u8) = .empty;
    for (headers) |header| {
        var block: [block_size]u8 = @splat(0);
        @memcpy(block[0..header.name.len], header.name);
        @memcpy(block[100..107], "0000644");
        @memcpy(block[124..136], &header.size);
        // The checksum counts its own field as spaces.
        @memset(block[148..156], ' ');
        block[156] = header.kind;
        @memcpy(block[257..263], "ustar\x00");
        var sum: u32 = 0;
        for (block) |byte| sum += byte;
        _ = try std.fmt.bufPrint(block[148..154], "{o:0>6}", .{sum});
        try tarred.appendSlice(arena, &block);
        try tarred.appendSlice(arena, header.data);
        try tarred.appendNTimes(arena, 0, std.mem.alignForward(usize, tarred.items.len, block_size) - tarred.items.len);
    }
    try tarred.appendNTimes(arena, 0, 2 * block_size);
    return compress(arena, .gzip, tarred.items);
}

fn zip(arena: Allocator, entries: []const Entry) ![]u8 {
    const local_header_size = 30;
    var out: std.Io.Writer.Allocating = .init(arena);
    var directory: std.Io.Writer.Allocating = .init(arena);
    const deflate = 8;
    for (entries) |entry| {
        std.debug.assert(entry.link == null);
        const data = try compress(arena, .raw, entry.data);
        const offset = out.written().len;
        // What the two headers share: the version needed, the flags, the method, the time and the
        // date, the checksum, the two sizes, and the lengths of the name and of what follows it.
        var shared: std.Io.Writer.Allocating = .init(arena);
        for ([_]u16{ 20, 0, deflate, 0, 0 }) |value| try shared.writer.writeInt(u16, value, .little);
        for ([_]u32{ Crc32.hash(entry.data), @intCast(data.len), @intCast(entry.data.len) }) |value| try shared.writer.writeInt(u32, value, .little);
        for ([_]u16{ @intCast(entry.name.len), 0 }) |value| try shared.writer.writeInt(u16, value, .little);

        try out.writer.writeAll(&std.zip.local_file_header_sig);
        try out.writer.writeAll(shared.written());
        std.debug.assert(out.written().len - offset == local_header_size);
        try out.writer.writeAll(entry.name);
        try out.writer.writeAll(data);

        try directory.writer.writeAll(&std.zip.central_file_header_sig);
        try directory.writer.writeInt(u16, 20, .little);
        try directory.writer.writeAll(shared.written());
        // The comment's length, the disk, and the attributes.
        try directory.writer.splatByteAll(0, 2 + 2 + 2 + 4);
        try directory.writer.writeInt(u32, @intCast(offset), .little);
        try directory.writer.writeAll(entry.name);
    }
    const start = out.written().len;
    try out.writer.writeAll(directory.written());
    try out.writer.writeAll(&std.zip.end_record_sig);
    for ([_]u16{ 0, 0, @intCast(entries.len), @intCast(entries.len) }) |value| try out.writer.writeInt(u16, value, .little);
    for ([_]u32{ @intCast(directory.written().len), @intCast(start) }) |value| try out.writer.writeInt(u32, value, .little);
    try out.writer.writeInt(u16, 0, .little);
    return out.written();
}

fn compress(arena: Allocator, container: flate.Container, data: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(arena, 64);
    const window = try arena.alloc(u8, flate.max_window_len);
    // Compressing the stand-in's program takes seconds, so one that large is only stored.
    if (data.len > 1024 * 1024) {
        var storer: flate.Compress.Raw = try .init(&out.writer, window, container);
        try storer.writer.writeAll(data);
        try storer.finish();
        return out.written();
    }
    var compressor: flate.Compress = try .init(&out.writer, window, container, .fastest);
    try compressor.writer.writeAll(data);
    try compressor.finish();
    return out.written();
}

/// An archive of the stand-in engine, whose program is the one in `stand_in_program.zig`.
pub const EngineArchive = struct {
    version: []const u8 = "1.1.0",
    target: Target = .host,
    /// The kind of the target's archives when null.
    kind: ?archive.Kind = null,
    /// What the program answers when asked for its version, when it isn't the archive's version.
    answer: ?[]const u8 = null,
    /// Whether the program stays when it is asked, until it is stopped.
    holds: bool = false,
};

pub fn makeEngine(arena: Allocator, engine: EngineArchive) ![]u8 {
    const program = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, @import("stand_in_program").path, arena, .unlimited);
    const top = try std.fmt.allocPrint(arena, "engine-v{s}-{f}/", .{ engine.version, engine.target });
    const answer = engine.answer orelse try std.fmt.allocPrint(arena, "engine {s}\n", .{engine.version});
    const entries = [_]Entry{
        .{ .name = top },
        .{ .name = try std.mem.concat(arena, u8, &.{ top, try engine.target.programFile(arena, "engine") }), .data = program, .executable = true },
        .{ .name = try std.mem.concat(arena, u8, &.{ top, "version.stdout.txt" }), .data = answer },
        .{ .name = try std.mem.concat(arena, u8, &.{ top, "tool.txt" }), .data = "tool" },
        .{ .name = try std.mem.concat(arena, u8, &.{ top, "hold" }) },
    };
    const kind: archive.Kind = engine.kind orelse if (engine.target.os == .windows) .zip else .tar_gz;
    return make(arena, kind, if (engine.holds) &entries else entries[0 .. entries.len - 1]);
}
