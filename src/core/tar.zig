//! Reading a tar, one entry after the other. The standard library's reader crashes the program on a
//! size that no file has, so an archive that isn't trusted can't be given to it.

const std = @import("std");
const Io = std.Io;

const block_size = 512;

/// More than any disk holds, and far enough from the highest number that adding to it is safe.
const largest_size = std.math.maxInt(i64);

pub const Error = error{
    /// It isn't a tar, or it says something that can't be.
    DamagedTar,
    /// An entry that is neither a file nor a folder: a link, a device, and the like.
    UnsupportedEntry,
} || Io.Reader.Error;

pub const Entry = struct {
    kind: enum { file, folder },
    /// As the archive has it, and valid until the next entry. Nothing checks that it is safe.
    name: []const u8,
    size: u64,
    /// Whether its owner may run it.
    executable: bool,
};

pub const Reader = struct {
    /// Its buffer holds a block at least.
    in: *Io.Reader,
    /// The bytes of the last entry that weren't read, and those that fill its last block.
    unread: u64 = 0,
    padding: u64 = 0,
    name_buffer: [Io.Dir.max_path_bytes]u8 = undefined,

    /// The next entry, or null after the last. What wasn't read of the one before is skipped.
    pub fn next(reader: *Reader) Error!?Entry {
        var name: []const u8 = "";
        var size: ?u64 = null;
        while (true) {
            try reader.in.discardAll64(reader.unread + reader.padding);
            reader.unread = 0;
            reader.padding = 0;
            // The end is a block of zeros. Some programs leave it out.
            const header: Header = .{ .bytes = reader.in.takeArray(block_size) catch |err| switch (err) {
                error.EndOfStream => return null,
                else => |other| return other,
            } };
            if (std.mem.allEqual(u8, header.bytes, 0)) return null;
            try header.check();
            const kind = header.bytes[156];
            const own_size = try header.size();
            reader.take(own_size);
            switch (kind) {
                '0', 0, '5' => {
                    if (size) |given| reader.take(given);
                    const mode = try header.number(100, 8);
                    if (name.len == 0) name = header.name(&reader.name_buffer);
                    const owner_runs = 0o100;
                    return .{
                        .kind = if (kind == '5') .folder else .file,
                        .name = name,
                        .size = reader.unread,
                        .executable = mode & owner_runs != 0,
                    };
                },
                // The name of the next entry, when it is long.
                'L' => {
                    if (own_size > reader.name_buffer.len) return error.DamagedTar;
                    const buffer = reader.name_buffer[0..@intCast(own_size)];
                    try reader.in.readSliceAll(buffer);
                    reader.unread = 0;
                    name = upToZero(buffer);
                },
                // Attributes of the next entry, which replace those of its header.
                'x' => {
                    var attributes: std.tar.PaxIterator = .{ .reader = reader.in, .size = std.math.cast(usize, own_size) orelse return error.DamagedTar };
                    while (attributes.next() catch |err| return attributeError(err)) |attribute| switch (attribute.kind) {
                        .path => name = attribute.value(&reader.name_buffer) catch |err| return attributeError(err),
                        .size => {
                            var digits: [std.fmt.count("{d}", .{std.math.maxInt(u64)})]u8 = undefined;
                            const text = attribute.value(&digits) catch |err| return attributeError(err);
                            const given = std.fmt.parseInt(u64, text, 10) catch return error.DamagedTar;
                            if (given > largest_size) return error.DamagedTar;
                            size = given;
                        },
                        .linkpath => return error.UnsupportedEntry,
                    };
                    reader.unread = 0;
                },
                // Attributes of all the entries, such as a comment. Nothing here needs them.
                'g' => {},
                else => return error.UnsupportedEntry,
            }
        }
    }

    /// Writes all that the last entry holds to `out`.
    pub fn stream(reader: *Reader, out: *Io.Writer) Io.Reader.StreamError!void {
        try reader.in.streamExact64(out, reader.unread);
        reader.unread = 0;
    }

    fn take(reader: *Reader, size: u64) void {
        reader.unread = size;
        reader.padding = std.mem.alignForward(u64, size, block_size) - size;
    }

    fn attributeError(err: anyerror) Error {
        return if (err == error.ReadFailed) error.ReadFailed else error.DamagedTar;
    }
};

const Header = struct {
    bytes: *const [block_size]u8,

    fn check(header: Header) Error!void {
        const place = 148;
        const length = 8;
        var sum: u64 = 0;
        for (header.bytes, 0..) |byte, index| {
            // Its own field counts as spaces.
            sum += if (index >= place and index < place + length) ' ' else byte;
        }
        if (try header.number(place, length) != sum) return error.DamagedTar;
    }

    fn size(header: Header) Error!u64 {
        const field = header.bytes[124..136];
        // GNU's way to write one that is too large for the digits: a binary number.
        const given = switch (field[0]) {
            0x80 => if (std.mem.allEqual(u8, field[1..4], 0)) std.mem.readInt(u64, field[4..12], .big) else return error.DamagedTar,
            else => try header.number(124, 12),
        };
        return if (given > largest_size) error.DamagedTar else given;
    }

    /// The number written in base 8 in a field.
    fn number(header: Header, start: usize, length: usize) Error!u64 {
        const text = std.mem.trim(u8, header.bytes[start..][0..length], " \x00");
        if (text.len == 0) return 0;
        return std.fmt.parseInt(u64, text, 8) catch error.DamagedTar;
    }

    fn name(header: Header, buffer: *[Io.Dir.max_path_bytes]u8) []const u8 {
        const short = upToZero(header.bytes[0..100]);
        const has_prefix = std.mem.eql(u8, header.bytes[257..262], "ustar") and (header.bytes[262] == 0 or header.bytes[262] == ' ');
        const prefix = if (has_prefix) upToZero(header.bytes[345..500]) else "";
        var out: Io.Writer = .fixed(buffer);
        if (prefix.len > 0) out.print("{s}/", .{prefix}) catch unreachable;
        out.writeAll(short) catch unreachable;
        return out.buffered();
    }
};

fn upToZero(text: []const u8) []const u8 {
    return text[0 .. std.mem.findScalar(u8, text, 0) orelse text.len];
}

comptime {
    // A name in two parts always fits.
    std.debug.assert(Io.Dir.max_path_bytes > 100 + 1 + 155);
}

const testing = std.testing;

test "the names and sizes that don't fit a header are read from what comes before it" {
    const folders = "a-folder-with-a-name-of-sixty-characters-as-few-folders-have/";
    const short = folders ++ folders ++ "file.txt";
    const long = folders ++ folders ++ folders ++ folders ++ "file.txt";
    var bytes: Io.Writer.Allocating = .init(testing.allocator);
    defer bytes.deinit();
    var writer: std.tar.Writer = .{ .underlying_writer = &bytes.writer };
    try writer.writeDir("top", .{});
    // In two parts, then in an entry before.
    try writer.writeFileBytes(short, "two parts", .{ .mode = 0o755 });
    try writer.writeFileBytes(long, "long", .{});
    try writer.finishPedantically();

    var in: Io.Reader = .fixed(bytes.written());
    var reader: Reader = .{ .in = &in };
    const folder = (try reader.next()).?;
    try testing.expect(folder.kind == .folder);
    try testing.expectEqualStrings("top", std.mem.trimEnd(u8, folder.name, "/"));
    const parts = (try reader.next()).?;
    try testing.expectEqualStrings(short, parts.name);
    try testing.expect(parts.executable);
    // What it holds is skipped.
    const file = (try reader.next()).?;
    try testing.expectEqualStrings(long, file.name);
    try testing.expect(!file.executable);
    var held: [16]u8 = undefined;
    var out: Io.Writer = .fixed(&held);
    try reader.stream(&out);
    try testing.expectEqualStrings("long", out.buffered());
    try testing.expectEqual(null, try reader.next());
}
