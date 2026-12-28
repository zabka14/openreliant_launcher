//! Reading a PNG file, of any colour type, depth and interlacing, for the pictures that mods bring.
//! The file isn't trusted: its sides are checked before anything is made for its pixels, and its
//! data must make exactly the pixels it says.

const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;

/// The longest side a picture may have, which is OpenReliant's limit.
const max_side = 16384;

pub const Error = Allocator.Error || error{
    NotPng,
    /// It ends early, or doesn't hold what it says.
    Damaged,
    /// It uses what PNG doesn't define, or a part this reader can't do without knowing.
    Unsupported,
    /// Its pixels are more than the caller takes.
    TooLarge,
};

pub const Picture = struct {
    width: u32,
    height: u32,
    /// Red, green, blue and alpha for each pixel, row by row from the top.
    rgba: []const u8,
};

const Color = enum(u8) {
    grey = 0,
    rgb = 2,
    indexed = 3,
    grey_alpha = 4,
    rgba = 6,

    fn channels(color: Color) u8 {
        return switch (color) {
            .grey, .indexed => 1,
            .grey_alpha => 2,
            .rgb => 3,
            .rgba => 4,
        };
    }

    fn allows(color: Color, depth: u8) bool {
        return switch (depth) {
            1, 2, 4 => color == .grey or color == .indexed,
            8 => true,
            16 => color != .indexed,
            else => false,
        };
    }
};

const Header = struct {
    width: u32,
    height: u32,
    depth: u8,
    color: Color,
    interlaced: bool,

    fn read(body: []const u8) Error!Header {
        if (body.len != 13) return error.Damaged;
        const width = std.mem.readInt(u32, body[0..4], .big);
        const height = std.mem.readInt(u32, body[4..8], .big);
        if (width == 0 or height == 0) return error.Damaged;
        if (width > max_side or height > max_side) return error.TooLarge;
        const color = std.enums.fromInt(Color, body[9]) orelse return error.Unsupported;
        if (!color.allows(body[8]) or body[10] != 0 or body[11] != 0 or body[12] > 1) return error.Unsupported;
        return .{ .width = width, .height = height, .depth = body[8], .color = color, .interlaced = body[12] == 1 };
    }

    fn bitsPerPixel(header: Header) usize {
        return @as(usize, header.color.channels()) * header.depth;
    }

    /// The bytes of a row of `width` pixels, without the byte that names its filter.
    fn rowSize(header: Header, width: usize) usize {
        return (width * header.bitsPerPixel() + 7) / 8;
    }
};

/// The pixels a pass gives: every `step`th from `first`, across and down.
const Pass = struct {
    first: [2]u32,
    step: [2]u32,

    fn count(pass: Pass, side: usize, length: u32) usize {
        if (length <= pass.first[side]) return 0;
        return (length - pass.first[side] + pass.step[side] - 1) / pass.step[side];
    }
};

const whole = [_]Pass{.{ .first = .{ 0, 0 }, .step = .{ 1, 1 } }};
const interlaced = [_]Pass{
    .{ .first = .{ 0, 0 }, .step = .{ 8, 8 } },
    .{ .first = .{ 4, 0 }, .step = .{ 8, 8 } },
    .{ .first = .{ 0, 4 }, .step = .{ 4, 8 } },
    .{ .first = .{ 2, 0 }, .step = .{ 4, 4 } },
    .{ .first = .{ 0, 2 }, .step = .{ 2, 4 } },
    .{ .first = .{ 1, 0 }, .step = .{ 2, 2 } },
    .{ .first = .{ 0, 1 }, .step = .{ 1, 2 } },
};

/// What tells a pixel's colour besides its samples.
const Palette = struct {
    /// Red, green, blue and alpha. A colour the file doesn't give is black.
    colors: [256][4]u8 = @splat(.{ 0, 0, 0, 255 }),
    /// The samples of the one colour that is clear, in a picture without alpha.
    clear: ?[3]u16 = null,
};

/// The picture in the PNG file `bytes`, in `arena`, when its pixels take at most `most` bytes.
pub fn read(arena: Allocator, bytes: []const u8, most: usize) Error!Picture {
    const signature = "\x89PNG\r\n\x1a\n";
    if (!std.mem.startsWith(u8, bytes, signature)) return error.NotPng;
    var rest = bytes[signature.len..];
    var header: ?Header = null;
    var palette: Palette = .{};
    var data: std.ArrayList(u8) = .empty;
    while (true) {
        // Its length, its name, its body, then its checksum.
        if (rest.len < 12) return error.Damaged;
        const length = std.mem.readInt(u32, rest[0..4], .big);
        if (length > rest.len - 12) return error.Damaged;
        const name = rest[4..8];
        const body = rest[8..][0..length];
        const sum = std.mem.readInt(u32, rest[8 + length ..][0..4], .big);
        if (std.hash.Crc32.hash(rest[4 .. 8 + length]) != sum) return error.Damaged;
        rest = rest[12 + length ..];

        const known = std.meta.stringToEnum(enum { IHDR, PLTE, tRNS, IDAT, IEND }, name) orelse {
            // A large first letter is for a part that a reader can't do without.
            if (std.ascii.isUpper(name[0])) return error.Unsupported;
            continue;
        };
        if (known == .IHDR) {
            if (header != null) return error.Damaged;
            header = try .read(body);
            if (@as(u64, header.?.width) * header.?.height * 4 > most) return error.TooLarge;
            continue;
        }
        const head = header orelse return error.Damaged;
        switch (known) {
            .IHDR => unreachable,
            .PLTE => {
                if (body.len % 3 != 0 or body.len / 3 > palette.colors.len) return error.Damaged;
                for (palette.colors[0 .. body.len / 3], 0..) |*color, at| color[0..3].* = body[at * 3 ..][0..3].*;
            },
            .tRNS => switch (head.color) {
                .indexed => {
                    if (body.len > palette.colors.len) return error.Damaged;
                    for (palette.colors[0..body.len], body) |*color, alpha| color[3] = alpha;
                },
                .grey => {
                    if (body.len != 2) return error.Damaged;
                    palette.clear = @splat(std.mem.readInt(u16, body[0..2], .big));
                },
                .rgb => {
                    if (body.len != 6) return error.Damaged;
                    var clear: [3]u16 = undefined;
                    for (&clear, 0..) |*level, at| level.* = std.mem.readInt(u16, body[at * 2 ..][0..2], .big);
                    palette.clear = clear;
                },
                .grey_alpha, .rgba => return error.Damaged,
            },
            .IDAT => try data.appendSlice(arena, body),
            .IEND => return draw(arena, head, &palette, data.items),
        }
    }
}

fn draw(arena: Allocator, header: Header, palette: *const Palette, data: []const u8) Error!Picture {
    const passes: []const Pass = if (header.interlaced) &interlaced else &whole;
    var rows_size: usize = 0;
    for (passes) |pass| {
        const across = pass.count(0, header.width);
        if (across > 0) rows_size += pass.count(1, header.height) * (1 + header.rowSize(across));
    }
    // The format can't pack more than about a thousand bytes in one.
    if (rows_size / 1032 > data.len) return error.Damaged;
    const rows = try arena.alloc(u8, rows_size);
    var in: std.Io.Reader = .fixed(data);
    const window = try arena.alloc(u8, flate.max_window_len);
    var decompress: flate.Decompress = .init(&in, .zlib, window);
    decompress.reader.readSliceAll(rows) catch return error.Damaged;

    const rgba = try arena.alloc(u8, @as(usize, header.width) * header.height * 4);
    var rest = rows;
    for (passes) |pass| {
        const across = pass.count(0, header.width);
        if (across == 0) continue;
        const size = header.rowSize(across);
        var above: ?[]const u8 = null;
        for (0..pass.count(1, header.height)) |down| {
            const row = rest[1..][0..size];
            try unfilter(rest[0], row, above, @max(1, header.bitsPerPixel() / 8));
            rest = rest[1 + size ..];
            above = row;
            const y = pass.first[1] + down * pass.step[1];
            for (0..across) |along| {
                const x = pass.first[0] + along * pass.step[0];
                rgba[(y * header.width + x) * 4 ..][0..4].* = pixel(header, palette, row, along);
            }
        }
    }
    return .{ .width = header.width, .height = header.height, .rgba = rgba };
}

/// Puts back the bytes of `row`, each of which is stored as what it adds to a guess from the bytes
/// before it: `step` back, `above`, and both.
fn unfilter(filter: u8, row: []u8, above: ?[]const u8, step: usize) error{Damaged}!void {
    if (filter > 4) return error.Damaged;
    if (filter == 0) return;
    for (row, 0..) |*byte, at| {
        const left: u8 = if (at >= step) row[at - step] else 0;
        const up: u8 = if (above) |line| line[at] else 0;
        const corner: u8 = if (above) |line| (if (at >= step) line[at - step] else 0) else 0;
        byte.* +%= switch (filter) {
            1 => left,
            2 => up,
            3 => @intCast((@as(u16, left) + up) / 2),
            else => nearest(left, up, corner),
        };
    }
}

/// Paeth's guess: the one of the three that is nearest to `left + up - corner`.
fn nearest(left: u8, up: u8, corner: u8) u8 {
    const guess = @as(i16, left) + up - corner;
    const to_left = @abs(guess - left);
    const to_up = @abs(guess - up);
    const to_corner = @abs(guess - corner);
    if (to_left <= to_up and to_left <= to_corner) return left;
    return if (to_up <= to_corner) up else corner;
}

fn pixel(header: Header, palette: *const Palette, row: []const u8, along: usize) [4]u8 {
    const channels = header.color.channels();
    var samples: [4]u16 = undefined;
    for (samples[0..channels], 0..) |*raw, channel| raw.* = sampleAt(row, header.depth, along * channels + channel);
    var levels: [4]u8 = undefined;
    const full = (@as(u32, 1) << @intCast(header.depth)) - 1;
    for (levels[0..channels], samples[0..channels]) |*level, raw| level.* = @intCast((@as(u32, raw) * 255 + full / 2) / full);
    return switch (header.color) {
        .indexed => palette.colors[samples[0]],
        .grey => .{ levels[0], levels[0], levels[0], if (palette.clear) |clear| if (clear[0] == samples[0]) 0 else 255 else 255 },
        .rgb => .{ levels[0], levels[1], levels[2], if (palette.clear) |clear| if (std.mem.eql(u16, &clear, samples[0..3])) 0 else 255 else 255 },
        .grey_alpha => .{ levels[0], levels[0], levels[0], levels[1] },
        .rgba => levels,
    };
}

fn sampleAt(row: []const u8, depth: u8, index: usize) u16 {
    if (depth == 16) return std.mem.readInt(u16, row[index * 2 ..][0..2], .big);
    if (depth == 8) return row[index];
    const per_byte = 8 / depth;
    const shift: u3 = @intCast(8 - depth * (index % per_byte + 1));
    return row[index / per_byte] >> shift & ((@as(u8, 1) << @intCast(depth)) - 1);
}

const testing = std.testing;

// Made by hand, with zlib for the pixels.
/// 2 by 2, whose second row is stored as what it adds to the first.
pub const sample = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x02\x00\x00\x00\x02\x08\x02\x00\x00\x00\xfd\xd4\x9a\x73\x00\x00\x00\x12\x49\x44\x41\x54\x78\xda\x63\x60\x64\x62\x66\x61\x65\x63\xe2\x02\x03\x00\x01\xb9\x00\x54\xb2\x90\x9d\x39\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
/// 3 by 1 in black and white.
const two_levels = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x03\x00\x00\x00\x01\x01\x00\x00\x00\x00\x33\x9b\x29\x19\x00\x00\x00\x0a\x49\x44\x41\x54\x78\xda\x63\x58\x00\x00\x00\xa2\x00\xa1\x71\x05\xcb\x41\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
/// 2 by 1, with two colours, the first half clear.
const indexed = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x02\x00\x00\x00\x01\x04\x03\x00\x00\x00\x06\x0c\x62\xb9\x00\x00\x00\x06\x50\x4c\x54\x45\x09\x08\x07\x06\x05\x04\x51\x58\xd7\x91\x00\x00\x00\x01\x74\x52\x4e\x53\x80\xad\x5e\x5b\x46\x00\x00\x00\x0a\x49\x44\x41\x54\x78\xda\x63\x60\x04\x00\x00\x03\x00\x02\xe6\x7d\xa7\x67\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
/// 1 by 1, with 16 bits a sample.
const deep = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x01\x00\x00\x00\x01\x10\x06\x00\x00\x00\x4f\x85\x18\xca\x00\x00\x00\x11\x49\x44\x41\x54\x78\xda\x63\xf8\xff\xbf\xa1\x81\x81\xa1\xbe\x1e\x00\x15\xf7\x03\xfd\xf9\x93\x5b\x9f\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
/// 3 by 3, in seven passes. A pixel's level is 10 times its row, plus its column.
const in_passes = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x03\x00\x00\x00\x03\x08\x04\x00\x00\x01\x8b\x26\x4d\xa2\x00\x00\x00\x20\x49\x44\x41\x54\x78\xda\x05\xc1\x31\x02\x00\x30\x04\xc0\xc0\xe8\x88\x11\xff\xff\x69\x7a\x07\xf2\x64\x3c\x09\x59\x49\xcb\xf6\x03\x66\xc4\x09\x5b\xfc\x23\xc8\x3f\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";

/// The bytes of a PNG file with these pixels, for a test that needs a larger one. They aren't
/// compressed.
pub fn build(arena: Allocator, width: u32, height: u32, rgba: []const u8) Allocator.Error![]u8 {
    var rows: std.ArrayList(u8) = .empty;
    for (0..height) |y| {
        try rows.append(arena, 0);
        try rows.appendSlice(arena, rgba[y * width * 4 ..][0 .. width * 4]);
    }
    var data: std.ArrayList(u8) = .empty;
    try data.appendSlice(arena, "\x78\x01");
    var rest: []const u8 = rows.items;
    while (true) {
        const size: u16 = @intCast(@min(rest.len, 0xffff));
        try data.append(arena, @intFromBool(rest.len == size));
        var sizes: [4]u8 = undefined;
        std.mem.writeInt(u16, sizes[0..2], size, .little);
        std.mem.writeInt(u16, sizes[2..4], ~size, .little);
        try data.appendSlice(arena, &sizes);
        try data.appendSlice(arena, rest[0..size]);
        rest = rest[size..];
        if (rest.len == 0) break;
    }
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, std.hash.Adler32.hash(rows.items), .big);
    try data.appendSlice(arena, &sum);

    var head: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, 6, 0, 0, 0 };
    std.mem.writeInt(u32, head[0..4], width, .big);
    std.mem.writeInt(u32, head[4..8], height, .big);
    var file: std.ArrayList(u8) = .empty;
    try file.appendSlice(arena, "\x89PNG\r\n\x1a\n");
    for ([_]struct { []const u8, []const u8 }{ .{ "IHDR", &head }, .{ "IDAT", data.items }, .{ "IEND", "" } }) |part| {
        const name, const body = part;
        var number: [4]u8 = undefined;
        std.mem.writeInt(u32, &number, @intCast(body.len), .big);
        try file.appendSlice(arena, &number);
        const start = file.items.len;
        try file.appendSlice(arena, name);
        try file.appendSlice(arena, body);
        std.mem.writeInt(u32, &number, std.hash.Crc32.hash(file.items[start..]), .big);
        try file.appendSlice(arena, &number);
    }
    return file.items;
}

test build {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    // More than one part of the data can hold.
    const rgba = try memory.allocator().alloc(u8, 200 * 100 * 4);
    for (rgba, 0..) |*byte, at| byte.* = @truncate(at * 7);
    const picture = try read(memory.allocator(), try build(memory.allocator(), 200, 100, rgba), rgba.len);
    try testing.expectEqual(200, picture.width);
    try testing.expectEqualSlices(u8, rgba, picture.rgba);
}

test "pictures of every kind are read" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    for ([_]struct { []const u8, u32, u32, []const u8 }{
        .{ sample, 2, 2, &.{ 1, 2, 3, 255, 4, 5, 6, 255, 11, 12, 13, 255, 14, 15, 16, 255 } },
        .{ two_levels, 3, 1, &.{ 255, 255, 255, 255, 0, 0, 0, 255, 255, 255, 255, 255 } },
        .{ indexed, 2, 1, &.{ 9, 8, 7, 128, 6, 5, 4, 255 } },
        .{ deep, 1, 1, &.{ 255, 128, 0, 127 } },
        .{ in_passes, 3, 3, &.{ 0, 0, 0, 255, 1, 1, 1, 255, 2, 2, 2, 255, 10, 10, 10, 255, 11, 11, 11, 255, 12, 12, 12, 255, 20, 20, 20, 255, 21, 21, 21, 255, 22, 22, 22, 255 } },
    }) |case| {
        const bytes, const width, const height, const rgba = case;
        const picture = try read(memory.allocator(), bytes, 1 << 20);
        try testing.expectEqual(width, picture.width);
        try testing.expectEqual(height, picture.height);
        try testing.expectEqualSlices(u8, rgba, picture.rgba);
    }
}

/// `sample` with `bytes` at `at`, and the checksum of its first part made right.
fn changed(comptime at: usize, comptime bytes: []const u8) [sample.len]u8 {
    var file: [sample.len]u8 = sample.*;
    @memcpy(file[at..][0..bytes.len], bytes);
    std.mem.writeInt(u32, file[29..33], std.hash.Crc32.hash(file[12..29]), .big);
    return file;
}

test "a picture is refused before anything is made for it" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectError(error.NotPng, read(arena, "GIF89a and more words", 1 << 20));
    try testing.expectError(error.TooLarge, read(arena, sample, 15));
    try testing.expectError(error.Damaged, read(arena, sample[0 .. sample.len - 1], 1 << 20));
    try testing.expectError(error.Damaged, read(arena, sample[0..8], 1 << 20));
    // Its sides, larger than its data can fill, larger than any, and none.
    try testing.expectError(error.Damaged, read(arena, &changed(16, "\x00\x00\x10\x00\x00\x00\x04\x00"), 1 << 24));
    try testing.expectError(error.TooLarge, read(arena, &changed(16, "\xff\xff\xff\xff\xff\xff\xff\xff"), std.math.maxInt(usize)));
    try testing.expectError(error.Damaged, read(arena, &changed(16, "\x00\x00\x00\x00"), 1 << 20));
    try testing.expectError(error.Damaged, read(arena, &changed(23, "\x03"), 1 << 20));
    // A depth and a colour that don't exist.
    try testing.expectError(error.Unsupported, read(arena, &changed(24, "\x03"), 1 << 20));
    try testing.expectError(error.Unsupported, read(arena, &changed(25, "\x05"), 1 << 20));
    // A byte of the pixels, whose checksum tells.
    var broken = changed(16, "");
    broken[45] ^= 1;
    try testing.expectError(error.Damaged, read(arena, &broken, 1 << 20));
}

test "made-up data never crashes" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    var random: std.Random.DefaultPrng = .init(21);
    const at = std.mem.find(u8, in_passes, "IDAT").?;
    const length = std.mem.readInt(u32, in_passes[at - 4 ..][0..4], .big);
    for (0..5_000) |_| {
        var file: [in_passes.len]u8 = in_passes.*;
        const body = file[at + 4 ..][0..length];
        for (0..random.random().uintAtMost(usize, 6)) |_| body[2 + random.random().uintLessThan(usize, body.len - 2)] = random.random().int(u8);
        std.mem.writeInt(u32, file[at + 4 + length ..][0..4], std.hash.Crc32.hash(file[at..][0 .. 4 + length]), .big);
        _ = read(memory.allocator(), &file, 1 << 20) catch {};
        _ = memory.reset(.retain_capacity);
    }
}
