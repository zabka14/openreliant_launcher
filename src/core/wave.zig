//! Reading a WAVE file of plain samples, of 8 or 16 bits. The file isn't trusted: each part of it is
//! checked against what the file holds. Compressed sounds are refused.

const std = @import("std");

pub const Error = error{ NotWave, Damaged, Unsupported };

pub const Sound = struct {
    /// How many times a second.
    rate: u32,
    channels: u8,
    /// The bits of a sample: 8, without a sign, or 16, with one and the low byte first.
    bits: u8,
    /// Whole samples of every channel, in turn.
    samples: []const u8,
};

/// The sound in the WAVE file `bytes`, whose samples stay there.
pub fn read(bytes: []const u8) Error!Sound {
    if (bytes.len < 12 or !std.mem.eql(u8, bytes[0..4], "RIFF") or !std.mem.eql(u8, bytes[8..12], "WAVE")) return error.NotWave;
    var rest = bytes[12..];
    var sound: ?Sound = null;
    while (rest.len >= 8) {
        const name = rest[0..4];
        const size = std.mem.readInt(u32, rest[4..8], .little);
        if (size > rest.len - 8) return error.Damaged;
        const body = rest[8..][0..size];
        // A part starts at an even place.
        rest = rest[@min(rest.len, 8 + @as(usize, size) + size % 2)..];
        if (std.mem.eql(u8, name, "fmt ")) {
            if (body.len < 16) return error.Damaged;
            const plain = 1;
            const channels = std.mem.readInt(u16, body[2..4], .little);
            const rate = std.mem.readInt(u32, body[4..8], .little);
            const bits = std.mem.readInt(u16, body[14..16], .little);
            if (std.mem.readInt(u16, body[0..2], .little) != plain) return error.Unsupported;
            if (channels < 1 or channels > 2 or rate < 4000 or rate > 192_000 or (bits != 8 and bits != 16)) return error.Unsupported;
            sound = .{ .rate = rate, .channels = @intCast(channels), .bits = @intCast(bits), .samples = "" };
        } else if (std.mem.eql(u8, name, "data")) {
            var whole = sound orelse return error.Damaged;
            const each = @as(usize, whole.channels) * whole.bits / 8;
            whole.samples = body[0 .. body.len - body.len % each];
            return if (whole.samples.len == 0) error.Damaged else whole;
        }
    }
    return error.Damaged;
}

const testing = std.testing;

/// Made by hand: three samples of 16 bits, 8000 a second, after a part to pass over.
pub const sample = "RIFF\x36\x00\x00\x00WAVE" ++ "LIST\x01\x00\x00\x00x\x00" ++
    "fmt \x10\x00\x00\x00\x01\x00\x01\x00\x40\x1f\x00\x00\x80\x3e\x00\x00\x02\x00\x10\x00" ++
    "data\x06\x00\x00\x00\x00\x00\xff\x7f\x00\x80";

test read {
    const sound = try read(sample);
    try testing.expectEqual(8000, sound.rate);
    try testing.expectEqual(1, sound.channels);
    try testing.expectEqual(16, sound.bits);
    try testing.expectEqualStrings("\x00\x00\xff\x7f\x00\x80", sound.samples);
    try testing.expectError(error.NotWave, read("RIFF"));
    try testing.expectError(error.Damaged, read(sample[0 .. sample.len - 1]));
    var compressed = sample.*;
    compressed[30] = 2;
    try testing.expectError(error.Unsupported, read(&compressed));
}

test "made-up sounds never crash the reader" {
    var random: std.Random.DefaultPrng = .init(26);
    const r = random.random();
    for (0..20_000) |_| {
        var bytes = sample.*;
        for (0..r.intRangeAtMost(usize, 1, 5)) |_| bytes[12 + r.uintLessThan(usize, bytes.len - 12)] = if (r.boolean()) r.int(u8) else 0xff;
        const cut = if (r.boolean()) bytes.len else r.uintAtMost(usize, bytes.len);
        if (read(bytes[0..cut])) |sound| try testing.expect(sound.samples.len <= cut) else |_| {}
    }
}
