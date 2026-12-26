//! RefPack, the compression of Electronic Arts' archives (`hog.zig`), in the one form OpenReliant
//! expands: the bytes `10 FB`, the expanded size on three bytes, then commands. A command copies
//! bytes from the input, then repeats bytes that came before in the output.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{
    /// The stream ends early, repeats what isn't there, or doesn't make the size it says.
    Damaged,
    /// It says it is larger than what the caller takes.
    TooLarge,
};

const magic = "\x10\xfb";
const header_len = magic.len + 3;

/// Whether `data` is a compressed stream: any other data is as it is stored.
pub fn isCompressed(data: []const u8) bool {
    return std.mem.startsWith(u8, data, magic);
}

/// What the stream `data` expands to, in `gpa`, when that is at most `most` bytes.
pub fn expand(gpa: Allocator, data: []const u8, most: usize) (Error || Allocator.Error)![]u8 {
    if (!isCompressed(data) or data.len < header_len) return error.Damaged;
    const size = std.mem.readInt(u24, data[magic.len..][0..3], .big);
    if (size > most) return error.TooLarge;
    const out = try gpa.alloc(u8, size);
    errdefer gpa.free(out);
    if (try expandInto(out, data[header_len..]) != size) return error.Damaged;
    return out;
}

/// What a command does: `literals` bytes from the input, then `length` bytes from `distance` back.
const Command = struct {
    literals: usize,
    length: usize = 0,
    distance: usize = 0,
    last: bool = false,
    /// The bytes the command itself takes.
    size: usize,

    fn read(input: []const u8) Error!Command {
        if (input.len == 0) return error.Damaged;
        const first: usize = input[0];
        const size: usize = switch (first) {
            0x00...0x7f => 2,
            0x80...0xbf => 3,
            0xc0...0xdf => 4,
            else => 1,
        };
        if (input.len < size) return error.Damaged;
        const b: usize = if (size > 1) input[1] else 0;
        const c: usize = if (size > 2) input[2] else 0;
        const d: usize = if (size > 3) input[3] else 0;
        return switch (first) {
            0x00...0x7f => .{ .size = size, .literals = first & 3, .length = (first >> 2 & 7) + 3, .distance = ((first & 0x60) << 3) + b + 1 },
            0x80...0xbf => .{ .size = size, .literals = b >> 6, .length = (first & 0x3f) + 4, .distance = ((b & 0x3f) << 8) + c + 1 },
            0xc0...0xdf => .{ .size = size, .literals = first & 3, .length = ((first & 0x0c) << 6) + d + 5, .distance = ((first & 0x10) << 12) + (b << 8) + c + 1 },
            0xe0...0xfb => .{ .size = size, .literals = ((first & 0x1f) << 2) + 4 },
            else => .{ .size = size, .literals = first & 3, .last = true },
        };
    }
};

fn expandInto(out: []u8, input: []const u8) Error!usize {
    var from: usize = 0;
    var to: usize = 0;
    while (true) {
        const command: Command = try .read(input[from..]);
        from += command.size;
        if (command.literals > input.len - from or command.literals > out.len - to) return error.Damaged;
        @memcpy(out[to..][0..command.literals], input[from..][0..command.literals]);
        from += command.literals;
        to += command.literals;
        if (command.last) return to;
        if (command.distance > to or command.length > out.len - to) return error.Damaged;
        // One byte at a time, since a match may repeat what it is making.
        for (0..command.length) |_| {
            out[to] = out[to - command.distance];
            to += 1;
        }
    }
}

const testing = std.testing;

/// Expands to twelve bytes: four literals, eight bytes from four back, and the end.
pub const sample = "\x10\xfb\x00\x00\x0c\xe0abcd\x14\x03\xfc";
pub const sample_expanded = "abcdabcdabcd";

fn expectExpanded(expected: []const u8, stream: []const u8) !void {
    const expanded = try expand(testing.allocator, stream, 1 << 20);
    defer testing.allocator.free(expanded);
    try testing.expectEqualStrings(expected, expanded);
}

test "every command is expanded" {
    try expectExpanded(sample_expanded, sample);
    try expectExpanded("", "\x10\xfb\x00\x00\x00\xfc");
    // The end carries up to three bytes, and so does a match before it copies.
    try expectExpanded("xyz", "\x10\xfb\x00\x00\x03\xffxyz");
    try expectExpanded("aaaa", "\x10\xfb\x00\x00\x04\x01\x00a\xfc");
    // The three-byte form: a byte, then four from one back.
    try expectExpanded("aaaaa", "\x10\xfb\x00\x00\x05\x80\x40\x00a\xfc");
    // The four-byte form: a byte, then five from one back.
    try expectExpanded("aaaaaa", "\x10\xfb\x00\x00\x06\xc1\x00\x00\x00a\xfc");
}

test "a damaged stream is refused, and so is one that is too large" {
    for ([_][]const u8{
        "\x10\xfb",
        "\x10\xfb\x00\x00\x0c",
        "\x10\xfb\x00\x00\x0c\xe0abc",
        "\x10\xfb\x00\x00\x0c\xe0abcd\x14\x04\xfc",
        "\x10\xfb\x00\x00\x0b\xe0abcd\x14\x03\xfc",
        "\x10\xfb\x00\x00\x0d\xe0abcd\x14\x03\xfc",
        "\x10\xfb\x00\x00\x0c\xe0abcd\x14\x03",
        "\x10\xfb\x00\x00\x0c\xc0",
        "plain words",
    }) |stream| try testing.expectError(error.Damaged, expand(testing.allocator, stream, 1 << 20));
    try testing.expectError(error.TooLarge, expand(testing.allocator, sample, 11));
}

test "made-up bytes never read or write out of place" {
    var random: std.Random.DefaultPrng = .init(21);
    var stream: [64]u8 = undefined;
    for (0..20_000) |_| {
        random.fill(&stream);
        stream[0..4].* = "\x10\xfb\x00\x00".*;
        const expanded = expand(testing.allocator, &stream, 1 << 20) catch continue;
        testing.allocator.free(expanded);
    }
}
