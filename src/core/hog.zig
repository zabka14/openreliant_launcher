//! Electronic Arts' `BIGF` archives, which games keep their files in, and mods come as: a header, a
//! list of names, then the files one after the other, all numbers big-endian. A file in it may be
//! compressed (`refpack.zig`). An archive has no folders.
//!
//! An archive is read by OpenReliant's rules, so that the launcher refuses what the game refuses. It
//! isn't trusted: what is read of it has a limit, and nothing it says is used before it is checked.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const refpack = @import("refpack.zig");

/// The most the launcher reads of an archive's list of names, which is thousands of files.
const max_directory = 8 * 1024 * 1024;

pub const Refused = error{
    NotAnArchive,
    /// It isn't as long as it says: a download that stopped, for one.
    WrongSize,
    /// Its list of files can't be read, or is empty.
    BadList,
    /// A file in it has a name that leads out of a folder.
    BadName,
    /// Its list is longer than the launcher reads.
    ListTooLong,
};

pub const Entry = struct {
    name: []const u8,
    offset: u32,
    /// As it is stored, which is compressed for some.
    size: u32,
};

pub const Archive = struct {
    io: Io,
    file: Io.File,
    /// In the archive's order. The first of two files of a name counts.
    entries: []const Entry,

    /// Opens the archive `name` in `folder`, whose list is in `arena`. An archive that opens is
    /// whole as far as its form tells: it has no checksum of its own.
    pub fn open(arena: Allocator, io: Io, folder: Io.Dir, name: []const u8) !Archive {
        const file = try folder.openFile(io, name, .{});
        errdefer file.close(io);
        const file_size = try file.length(io);
        var header: [16]u8 = undefined;
        if (try file.readPositionalAll(io, &header, 0) != header.len) return error.NotAnArchive;
        if (!std.mem.eql(u8, header[0..4], "BIGF")) return error.NotAnArchive;
        if (std.mem.readInt(u32, header[4..8], .big) != file_size) return error.WrongSize;
        const count = std.mem.readInt(u32, header[8..12], .big);
        const list_end = std.mem.readInt(u32, header[12..16], .big);
        if (list_end < header.len or list_end > file_size) return error.BadList;
        if (list_end - header.len > max_directory) return error.ListTooLong;
        const list = try arena.alloc(u8, list_end - header.len);
        if (try file.readPositionalAll(io, list, header.len) != list.len) return error.BadList;

        var entries: std.ArrayList(Entry) = .empty;
        var rest: []const u8 = list;
        for (0..count) |_| {
            const entry = try nextEntry(&rest, @intCast(file_size)) orelse break;
            try entries.append(arena, entry);
        }
        if (entries.items.len == 0) return error.BadList;
        return .{ .io = io, .file = file, .entries = entries.items };
    }

    pub fn close(archive: *Archive) void {
        archive.file.close(archive.io);
        archive.* = undefined;
    }

    /// The file called `name`, in any case.
    pub fn find(archive: *const Archive, name: []const u8) ?Entry {
        for (archive.entries) |entry| if (std.ascii.eqlIgnoreCase(entry.name, name)) return entry;
        return null;
    }

    /// What the file `entry` holds, in `arena`, when that is at most `most` bytes, stored and
    /// expanded.
    pub fn read(archive: *const Archive, arena: Allocator, entry: Entry, most: usize) ![]const u8 {
        if (entry.size > most) return error.TooLarge;
        const stored = try arena.alloc(u8, entry.size);
        if (try archive.file.readPositionalAll(archive.io, stored, entry.offset) != stored.len) return error.Damaged;
        return if (refpack.isCompressed(stored)) refpack.expand(arena, stored, most) else stored;
    }
};

/// Takes the next file off `list`. Null at bytes that aren't one, which end the list: two of the
/// archives games came with have such an end.
fn nextEntry(list: *[]const u8, file_size: u32) error{BadName}!?Entry {
    const bytes = list.*;
    if (bytes.len < 8) return null;
    const offset = std.mem.readInt(u32, bytes[0..4], .big);
    const size = std.mem.readInt(u32, bytes[4..8], .big);
    if (offset > file_size or size > file_size - offset) return null;
    const name = std.mem.sliceTo(bytes[8..], 0);
    if (name.len == bytes.len - 8 or !isPrintable(name)) return null;
    if (!isFileName(name)) return error.BadName;
    list.* = bytes[8 + name.len + 1 ..];
    return .{ .name = name, .offset = offset, .size = size };
}

fn isPrintable(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |character| if (character < 0x20 or character >= 0x7f) return false;
    return true;
}

/// Whether `name` can be a file of an archive, and of a mod: printable ASCII, and the name of a file
/// in one folder on every system.
pub fn isFileName(name: []const u8) bool {
    if (!isPrintable(name) or std.mem.findAny(u8, name, "/\\:") != null) return false;
    return !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..");
}

const testing = std.testing;

/// A file for an archive that a test makes.
pub const Member = struct { name: []const u8, data: []const u8 };

/// The bytes of an archive of `members`, stored as they are given.
pub fn build(arena: Allocator, members: []const Member) Allocator.Error![]u8 {
    var start: usize = 16;
    for (members) |member| start += 8 + member.name.len + 1;
    var bytes: std.ArrayList(u8) = .empty;
    try bytes.appendSlice(arena, "BIGF\x00\x00\x00\x00");
    try appendNumber(arena, &bytes, members.len);
    try appendNumber(arena, &bytes, start);
    var at = start;
    for (members) |member| {
        try appendNumber(arena, &bytes, at);
        try appendNumber(arena, &bytes, member.data.len);
        try bytes.appendSlice(arena, member.name);
        try bytes.append(arena, 0);
        at += member.data.len;
    }
    for (members) |member| try bytes.appendSlice(arena, member.data);
    std.mem.writeInt(u32, bytes.items[4..8], @intCast(bytes.items.len), .big);
    return bytes.items;
}

fn appendNumber(arena: Allocator, bytes: *std.ArrayList(u8), number: usize) Allocator.Error!void {
    var written: [4]u8 = undefined;
    std.mem.writeInt(u32, &written, @intCast(number), .big);
    try bytes.appendSlice(arena, &written);
}

const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,

    fn create() Fixture {
        return .{ .memory = .init(testing.allocator), .tmp = testing.tmpDir(.{}) };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn open(fixture: *Fixture, bytes: []const u8) !Archive {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "one", .data = bytes });
        return .open(fixture.memory.allocator(), testing.io, fixture.tmp.dir, "one");
    }

    fn expectRefused(fixture: *Fixture, expected: anyerror, bytes: []const u8) !void {
        var archive = fixture.open(bytes) catch |err| return testing.expectEqual(expected, err);
        archive.close();
        return error.TestExpectedError;
    }
};

test "the files of an archive are listed and read, compressed or not" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    var archive = try fixture.open(try build(arena, &.{
        .{ .name = "Words.txt", .data = "as they are" },
        .{ .name = "packed.dat", .data = refpack.sample },
        .{ .name = "words.TXT", .data = "hidden by the first" },
        .{ .name = "broken.dat", .data = refpack.sample[0..8] },
    }));
    defer archive.close();
    try testing.expectEqual(4, archive.entries.len);
    try testing.expectEqualStrings("Words.txt", archive.entries[0].name);
    try testing.expectEqualStrings("as they are", try archive.read(arena, archive.find("WORDS.txt").?, 100));
    try testing.expectEqualStrings(refpack.sample_expanded, try archive.read(arena, archive.find("packed.dat").?, 100));
    try testing.expectError(error.Damaged, archive.read(arena, archive.find("broken.dat").?, 100));
    try testing.expectError(error.TooLarge, archive.read(arena, archive.find("words.txt").?, 10));
    try testing.expectEqual(null, archive.find("other"));
}

test "an archive the game refuses is refused" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const members: []const Member = &.{.{ .name = "a.dat", .data = "12345" }};
    const good = try build(arena, members);

    try fixture.expectRefused(error.NotAnArchive, "");
    try fixture.expectRefused(error.NotAnArchive, "BIGF\x00\x00");
    try fixture.expectRefused(error.NotAnArchive, "PK\x03\x04 and some more words");
    try fixture.expectRefused(error.WrongSize, good[0 .. good.len - 1]);
    try fixture.expectRefused(error.WrongSize, try std.mem.concat(arena, u8, &.{ good, "x" }));
    for ([_]u32{ 0, 15, @intCast(good.len + 1), std.math.maxInt(u32) }) |list_end| {
        const bad = try arena.dupe(u8, good);
        std.mem.writeInt(u32, bad[12..16], list_end, .big);
        try fixture.expectRefused(error.BadList, bad);
    }
    try fixture.expectRefused(error.BadList, try build(arena, &.{}));
    for ([_][]const u8{ "../a", "a/b", "a\\b", "c:a", ".", ".." }) |name| {
        try fixture.expectRefused(error.BadName, try build(arena, &.{ .{ .name = "fine", .data = "" }, .{ .name = name, .data = "" } }));
    }
}

test "the list ends at bytes that aren't a file" {
    var fixture: Fixture = .create();
    defer fixture.destroy();
    const arena = fixture.memory.allocator();
    const good = try build(arena, &.{ .{ .name = "a", .data = "1" }, .{ .name = "b", .data = "2" } });
    // The second says it starts past the end.
    const bad = try arena.dupe(u8, good);
    std.mem.writeInt(u32, bad[16 + 10 ..][0..4], 0xcdcdcdcd, .big);
    // A count larger than the list is no reason to refuse it.
    std.mem.writeInt(u32, bad[8..12], std.math.maxInt(u32), .big);
    var archive = try fixture.open(bad);
    defer archive.close();
    try testing.expectEqual(1, archive.entries.len);
    try fixture.expectRefused(error.BadList, try build(arena, &.{.{ .name = "\x01", .data = "" }}));
}
