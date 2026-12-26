//! Taking one file of a disc's own folder off an image of the disc, without mounting anything. The
//! image isn't trusted: every place, size and count in it is checked against the file and against a
//! limit before it is used.
//!
//! An image holds the disc's sectors one after the other: only their 2048 bytes of data (`.iso`), or
//! all of their 2352 bytes (`.bin`, `.img`). A Nero image (`.nrg`) has a table at its end that says
//! where they start. Other kinds aren't read here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// The data of a sector.
const block_size = 2048;
/// All that a sector of data holds: 12 bytes that every one starts with, its address, its mode, then
/// its data, and what corrects its errors.
const raw_size = 2352;
const sync = [_]u8{0x00} ++ @as([10]u8, @splat(0xff)) ++ [_]u8{0x00};

/// Where the disc says what it holds, and how many sectors the reader looks at for that.
const first_descriptor = 16;
const most_descriptors = 32;
/// The most that is read of the list of the disc's own folder: thousands of files.
const most_listing = 1024 * 1024;

pub const Error = error{
    /// It isn't an image that this reader knows, or it isn't one of a disc with files.
    NotAnImage,
    /// It ends early, or says what can't be.
    Damaged,
    /// The file is larger than the caller takes.
    TooLarge,
};

/// Whatever holds an image: a file, or bytes in the tests.
pub const Source = union(enum) {
    file: struct { io: Io, file: Io.File },
    bytes: []const u8,

    fn length(source: Source) !u64 {
        return switch (source) {
            .file => |given| given.file.length(given.io),
            .bytes => |bytes| bytes.len,
        };
    }

    /// Fills `out` from the place `at`.
    fn read(source: Source, out: []u8, at: u64) !void {
        switch (source) {
            .file => |given| if (try given.file.readPositionalAll(given.io, out, at) != out.len) return error.Damaged,
            .bytes => |bytes| {
                if (at > bytes.len or bytes.len - at < out.len) return error.Damaged;
                @memcpy(out, bytes[@intCast(at)..][0..out.len]);
            },
        }
    }
};

/// The sectors of an image.
/// Where a raw sector says which form it has, and where its data starts in each.
const form_at = 15;
const form1_data = 16;
/// In the second form 8 more bytes come before the data. One of them has a bit for the sectors that
/// have sound or video in its place.
const form2_data = 24;
const form2_flags_at = 18;
const no_data = 0x20;

const Sectors = struct {
    source: Source,
    start: u64 = 0,
    /// The bytes from a sector to the next.
    size: u32,
    count: u64,

    fn open(source: Source) !Sectors {
        const length = try source.length();
        if (try neroTrack(source, length)) |sectors| return sectors;
        var begin: [sync.len]u8 = undefined;
        if (length < raw_size) return error.NotAnImage;
        try source.read(&begin, 0);
        const size: u32 = if (std.mem.eql(u8, &begin, &sync)) raw_size else block_size;
        return .{ .source = source, .size = size, .count = length / size };
    }

    /// Fills `out`, a whole number of blocks, with the data of the sectors from `first`.
    fn read(sectors: Sectors, first: u64, out: []u8) !void {
        const count = out.len / block_size;
        if (first > sectors.count or sectors.count - first < count) return error.Damaged;
        if (sectors.size == block_size) return sectors.source.read(out, sectors.start + first * block_size);
        var batch: [32 * raw_size]u8 = undefined;
        var done: usize = 0;
        while (done < count) {
            const taken: usize = @min(count - done, batch.len / raw_size);
            try sectors.source.read(batch[0 .. taken * raw_size], sectors.start + (first + done) * raw_size);
            for (0..taken) |index| {
                const sector = batch[index * raw_size ..][0..raw_size];
                if (!std.mem.eql(u8, sector[0..sync.len], &sync)) return error.Damaged;
                const data: usize = switch (sector[form_at]) {
                    1 => form1_data,
                    2 => if (sector[form2_flags_at] & no_data != 0) return error.Damaged else form2_data,
                    else => return error.Damaged,
                };
                @memcpy(out[(done + index) * block_size ..][0..block_size], sector[data..][0..block_size]);
            }
            done += taken;
        }
    }
};

/// The first track of data that the table of a Nero image gives, or null for another file. The form is
/// the one OpenReliant reads: a footer that says where the table starts, then parts with a name and a
/// size. Images written a track at a time have other parts, and aren't read.
fn neroTrack(source: Source, length: u64) !?Sectors {
    var footer: [12]u8 = undefined;
    if (length < footer.len) return null;
    try source.read(&footer, length - footer.len);
    const table_start: u64 = if (std.mem.eql(u8, footer[0..4], "NER5"))
        std.mem.readInt(u64, footer[4..12], .big)
    else if (std.mem.eql(u8, footer[4..8], "NERO"))
        std.mem.readInt(u32, footer[8..12], .big)
    else
        return null;
    var buffer: [64 * 1024]u8 = undefined;
    if (table_start >= length or length - table_start > buffer.len) return error.NotAnImage;
    const table = buffer[0..@intCast(length - table_start)];
    try source.read(table, table_start);
    var rest: []const u8 = table;
    while (rest.len >= 8) {
        const name = rest[0..4];
        const size = std.mem.readInt(u32, rest[4..8], .big);
        if (size > rest.len - 8) return error.Damaged;
        const body = rest[8..][0..size];
        rest = rest[8 + size ..];
        const wide = std.mem.eql(u8, name, "DAOX");
        if (!wide and !std.mem.eql(u8, name, "DAOI")) continue;
        // The disc's own part, then one for each track.
        const disc_part = 22;
        var tracks = body[@min(disc_part, body.len)..];
        const track_size: usize = if (wide) 42 else 30;
        while (tracks.len >= track_size) : (tracks = tracks[track_size..]) {
            const music = 7;
            if (std.mem.readInt(u16, tracks[14..16], .big) == music) continue;
            const sector = std.mem.readInt(u16, tracks[12..14], .big);
            const start = if (wide) std.mem.readInt(u64, tracks[26..34], .big) else std.mem.readInt(u32, tracks[22..26], .big);
            const end = if (wide) std.mem.readInt(u64, tracks[34..42], .big) else std.mem.readInt(u32, tracks[26..30], .big);
            if (sector != block_size and sector != raw_size) return error.NotAnImage;
            if (start > end or end > table_start) return error.Damaged;
            return .{ .source = source, .start = start, .size = sector, .count = (end - start) / sector };
        }
    }
    return error.NotAnImage;
}

/// What the file `name` of the disc's own folder holds, in `arena`, when that is at most `most` bytes.
/// The name matches in any case. Null when the disc has no such file.
pub fn readFile(arena: Allocator, source: Source, name: []const u8, most: usize) !?[]const u8 {
    const sectors: Sectors = try .open(source);
    var block: [block_size]u8 = undefined;
    const root = for (first_descriptor..first_descriptor + most_descriptors) |place| {
        sectors.read(place, &block) catch |err| return if (err == error.Damaged) error.NotAnImage else err;
        if (!std.mem.eql(u8, block[1..6], "CD001")) return error.NotAnImage;
        const with_names = 1;
        const last = 255;
        switch (block[0]) {
            // The names in capitals that every disc has.
            with_names => break block[156..190],
            last => return error.NotAnImage,
            else => {},
        }
    } else return error.NotAnImage;
    if (std.mem.readInt(u16, block[128..130], .little) != block_size) return error.NotAnImage;

    const listing = try readExtent(arena, sectors, root, most_listing);
    var at: usize = 0;
    while (at < listing.len) {
        const size = listing[at];
        if (size == 0) {
            // No record crosses the end of a block.
            at = std.mem.alignForward(usize, at + 1, block_size);
            continue;
        }
        if (size < record_size or size > listing.len - at) return error.Damaged;
        const record = listing[at..][0..size];
        at += size;
        const name_size = record[32];
        if (name_size > size - record_size) return error.Damaged;
        const flags = record[25];
        const is_folder = flags & 2 != 0;
        const goes_on = flags & 0x80 != 0;
        if (is_folder or !std.ascii.eqlIgnoreCase(plain(record[record_size..][0..name_size]), name)) continue;
        // Over 4 GB, in several parts.
        if (goes_on) return error.TooLarge;
        return try readExtent(arena, sectors, record, most);
    }
    return null;
}

/// A record of a folder's list, before its name.
const record_size = 33;

/// The bytes that `record` says are its own.
fn readExtent(arena: Allocator, sectors: Sectors, record: []const u8, most: usize) ![]const u8 {
    const first = std.mem.readInt(u32, record[2..6], .little);
    const size = std.mem.readInt(u32, record[10..14], .little);
    if (size > most) return error.TooLarge;
    const count = (@as(u64, size) + block_size - 1) / block_size;
    // Before any memory is taken for it.
    if (first > sectors.count or sectors.count - first < count) return error.Damaged;
    const bytes = try arena.alloc(u8, @intCast(count * block_size));
    try sectors.read(first, bytes);
    return bytes[0..size];
}

/// `name` as a person writes it, without the version that a disc gives, such as `;1`.
fn plain(name: []const u8) []const u8 {
    const end = std.mem.findScalar(u8, name, ';') orelse name.len;
    return std.mem.trimEnd(u8, name[0..end], ".");
}

const testing = std.testing;

/// How a test's image keeps the sectors.
pub const Form = enum { data, raw, raw_second_mode, nero, old_nero };

/// A file for an image that a test makes.
pub const Member = struct { name: []const u8, data: []const u8 };

/// The bytes of an image of a disc with `members` in its own folder, made by hand.
pub fn build(arena: Allocator, form: Form, members: []const Member) Allocator.Error![]u8 {
    const listing_at = 18;
    var blocks: std.ArrayList(u8) = .empty;
    try blocks.appendNTimes(arena, 0, (listing_at + 1) * block_size);
    var listing: std.ArrayList(u8) = .empty;
    for ([_][]const u8{ "\x00", "\x01" }) |own| try appendRecord(arena, &listing, own, listing_at, block_size, 2);
    // A folder of that name isn't the file.
    if (members.len > 0) try appendRecord(arena, &listing, members[0].name, listing_at, block_size, 2);
    for (members) |member| {
        try appendRecord(arena, &listing, try std.mem.concat(arena, u8, &.{ member.name, ";1" }), @intCast(blocks.items.len / block_size), @intCast(member.data.len), 0);
        try blocks.appendSlice(arena, member.data);
        try blocks.appendNTimes(arena, 0, std.mem.alignForward(usize, blocks.items.len, block_size) - blocks.items.len);
    }
    std.debug.assert(listing.items.len <= block_size);
    @memcpy(blocks.items[listing_at * block_size ..][0..listing.items.len], listing.items);
    const descriptor = blocks.items[first_descriptor * block_size ..][0..block_size];
    @memcpy(descriptor[0..7], "\x01CD001\x01");
    std.mem.writeInt(u16, descriptor[128..130], block_size, .little);
    var root: std.ArrayList(u8) = .empty;
    try appendRecord(arena, &root, "\x00", listing_at, block_size, 2);
    @memcpy(descriptor[156..190], root.items[0..34]);
    @memcpy(blocks.items[(first_descriptor + 1) * block_size ..][0..7], "\xffCD001\x01");
    if (form == .data) return blocks.items;

    var image: std.ArrayList(u8) = .empty;
    const nero = form == .nero or form == .old_nero;
    // What a disc has before its first track.
    if (nero) try image.appendNTimes(arena, 0, 3 * raw_size);
    const start = image.items.len;
    var at: usize = 0;
    while (at < blocks.items.len) : (at += block_size) {
        try image.appendSlice(arena, &(sync ++ [_]u8{ 0, 2, 0 }));
        const second = form == .raw_second_mode;
        try image.append(arena, if (second) 2 else 1);
        if (second) try image.appendNTimes(arena, 0, 8);
        try image.appendSlice(arena, blocks.items[at..][0..block_size]);
        try image.appendNTimes(arena, 0, raw_size - block_size - 16 - @as(usize, if (second) 8 else 0));
    }
    if (!nero) return image.items;
    const end = image.items.len;
    const wide = form == .nero;
    try image.appendSlice(arena, "CUEX\x00\x00\x00\x02\x01\x02");
    try image.appendSlice(arena, if (wide) "DAOX" else "DAOI");
    const track_size: u32 = if (wide) 42 else 30;
    try appendBig(arena, &image, u32, 22 + 2 * track_size);
    try image.appendNTimes(arena, 0, 22);
    for ([_]u16{ 7, 0 }) |mode| {
        try image.appendNTimes(arena, 0, 12);
        try appendBig(arena, &image, u16, raw_size);
        try appendBig(arena, &image, u16, mode);
        try appendBig(arena, &image, u16, 0);
        for ([_]usize{ 0, start, end }) |place| if (wide) try appendBig(arena, &image, u64, place) else try appendBig(arena, &image, u32, @intCast(place));
    }
    try image.appendSlice(arena, "END!\x00\x00\x00\x00");
    try image.appendSlice(arena, if (wide) "NER5" else "NERO");
    if (wide) try appendBig(arena, &image, u64, end) else try appendBig(arena, &image, u32, @intCast(end));
    return image.items;
}

fn appendBig(arena: Allocator, bytes: *std.ArrayList(u8), comptime T: type, value: T) Allocator.Error!void {
    var written: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &written, value, .big);
    try bytes.appendSlice(arena, &written);
}

fn appendRecord(arena: Allocator, listing: *std.ArrayList(u8), name: []const u8, first: u32, size: u32, flags: u8) Allocator.Error!void {
    const start = listing.items.len;
    try listing.appendNTimes(arena, 0, std.mem.alignForward(usize, record_size + name.len, 2));
    const record = listing.items[start..];
    record[0] = @intCast(record.len);
    std.mem.writeInt(u32, record[2..6], first, .little);
    std.mem.writeInt(u32, record[6..10], first, .big);
    std.mem.writeInt(u32, record[10..14], size, .little);
    std.mem.writeInt(u32, record[14..18], size, .big);
    record[25] = flags;
    record[32] = @intCast(name.len);
    @memcpy(record[record_size..][0..name.len], name);
}

test "a file is read from each kind of image" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    // Longer than the sectors that are read at once.
    const long = try arena.alloc(u8, 40 * block_size + 7);
    for (long, 0..) |*byte, at| byte.* = @truncate(at / 251);
    for (std.enums.values(Form)) |form| {
        const image = try build(arena, form, &.{ .{ .name = "ONE.TXT", .data = "words" }, .{ .name = "LONG.BIN", .data = long } });
        const source: Source = .{ .bytes = image };
        try testing.expectEqualStrings("words", (try readFile(arena, source, "One.txt", 100)).?);
        try testing.expectEqualSlices(u8, long, (try readFile(arena, source, "LONG.BIN", long.len)).?);
        try testing.expectError(error.TooLarge, readFile(arena, source, "LONG.BIN", long.len - 1));
        try testing.expectEqual(null, try readFile(arena, source, "TWO.TXT", 100));
    }
}

test "what isn't a whole image is refused" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectError(error.NotAnImage, readFile(arena, .{ .bytes = "" }, "A", 1));
    const zeros = try arena.alloc(u8, 60 * block_size);
    @memset(zeros, 0);
    try testing.expectError(error.NotAnImage, readFile(arena, .{ .bytes = zeros }, "A", 1));
    for ([_]Form{ .data, .raw }) |form| {
        const image = try build(arena, form, &.{.{ .name = "ONE.TXT", .data = "words" }});
        try testing.expectError(error.Damaged, readFile(arena, .{ .bytes = image[0 .. image.len - block_size] }, "ONE.TXT", 100));
    }
    // A file that says it is where the disc has nothing.
    const image = try build(arena, .data, &.{.{ .name = "ONE.TXT", .data = "words" }});
    const record = std.mem.find(u8, image, "ONE.TXT;1").? - record_size;
    std.mem.writeInt(u32, image[record + 2 ..][0..4], std.math.maxInt(u32), .little);
    try testing.expectError(error.Damaged, readFile(arena, .{ .bytes = image }, "ONE.TXT", 100));
}

test "made-up images never crash the reader" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    var made: std.heap.ArenaAllocator = .init(testing.allocator);
    defer made.deinit();
    var random: std.Random.DefaultPrng = .init(26);
    const r = random.random();
    for (std.enums.values(Form)) |form| {
        const image = try build(made.allocator(), form, &.{.{ .name = "ONE.TXT", .data = "words" }});
        const copy = try made.allocator().dupe(u8, image);
        // The parts that say where things are: the descriptors, the list, and a table at the end.
        const sector: usize = if (form == .data) block_size else raw_size;
        const lead: usize = if (form == .nero or form == .old_nero) 3 * raw_size else 0;
        const parts = [_][2]usize{ .{ lead + 16 * sector, 220 }, .{ lead + 18 * sector, 260 }, .{ image.len - 160, 160 } };
        for (0..3_000) |_| {
            @memcpy(copy, image);
            for (0..r.intRangeAtMost(usize, 1, 6)) |_| {
                const part = parts[r.uintLessThan(usize, parts.len)];
                copy[part[0] + r.uintLessThan(usize, part[1])] = if (r.boolean()) r.int(u8) else 0xff;
            }
            const cut = if (r.uintLessThan(u8, 8) == 0) r.uintAtMost(usize, copy.len) else copy.len;
            if (readFile(memory.allocator(), .{ .bytes = copy[0..cut] }, "ONE.TXT", 4096)) |found| {
                if (found) |bytes| try testing.expect(bytes.len <= 4096);
            } else |_| {}
            _ = memory.reset(.retain_capacity);
        }
    }
}
