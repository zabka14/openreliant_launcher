//! Finding what a Windows program or library keeps in its resources, by name. The file is only read
//! as data: nothing of it is loaded by the system, or run. It isn't trusted: every place and size in
//! it is checked against the file, and the walk goes three levels down and no further.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{
    NotAProgram,
    /// It says what can't be.
    Damaged,
};

/// More than any program has, for each list and for the whole file.
const most_entries = 4096;
const most_visited = 64 * 1024;

/// Where the start of a program says where its own header is, and the size of that start.
const header_at = 60;
const start_size = 64;
/// The header, up to the optional one, whose size depends on the kind of program.
const header_size = 24;
/// The directories in the optional header, by the program's kind: after what a 32-bit and a 64-bit one
/// have before. Their count is right before them.
const Kind = enum(u16) {
    bits32 = 0x10b,
    bits64 = 0x20b,
    _,

    fn directories(kind: Kind) ?usize {
        return switch (kind) {
            .bits32 => 96,
            .bits64 => 112,
            _ => null,
        };
    }
};
/// Each directory is a place and a size. That of the resources is the third.
const directory_size = 8;
const resources_directory = 2;

pub const Resources = struct {
    file: []const u8,
    /// The place in the file of the lists of the resources. Places in them count from here.
    base: usize,
    sections: []const u8,

    /// The resources of the program `file`, or null when it has none.
    pub fn open(file: []const u8) Error!?Resources {
        if (file.len < start_size or !std.mem.eql(u8, file[0..2], "MZ")) return error.NotAProgram;
        const start = std.mem.readInt(u32, file[header_at..start_size], .little);
        const head = slice(file, start, header_size) orelse return error.NotAProgram;
        if (!std.mem.eql(u8, head[0..4], "PE\x00\x00")) return error.NotAProgram;
        const section_count = std.mem.readInt(u16, head[6..8], .little);
        const optional_size = std.mem.readInt(u16, head[20..22], .little);
        const optional = slice(file, @as(u64, start) + header_size, optional_size) orelse return error.Damaged;
        const sections = slice(file, @as(u64, start) + header_size + optional_size, @as(u64, section_count) * section_size) orelse return error.Damaged;
        if (optional.len < 2) return error.Damaged;
        const kind: Kind = @fromBackingInt(@intCast(std.mem.readInt(u16, optional[0..2], .little)));
        const directories = kind.directories() orelse return error.NotAProgram;
        const directory = slice(optional, directories + resources_directory * directory_size, directory_size) orelse return null;
        const count = std.mem.readInt(u32, optional[directories - 4 ..][0..4], .little);
        if (count <= resources_directory) return null;
        const place = std.mem.readInt(u32, directory[0..4], .little);
        if (place == 0) return null;
        var resources: Resources = .{ .file = file, .base = 0, .sections = sections };
        resources.base = resources.offsetOf(place) orelse return error.Damaged;
        return resources;
    }

    /// The bytes of the resource called `name`, in any case, of the type `kind`, or of any type when
    /// that is null. The first language there is counts. Null when there is none, or when what the
    /// file says of it can't be.
    pub fn find(resources: Resources, kind: ?[]const u8, name: []const u8) ?[]const u8 {
        var visited: usize = 0;
        var kinds = resources.list(0) orelse return null;
        while (kinds.next(&visited)) |of_kind| {
            if (kind) |wanted| if (!resources.isNamed(of_kind, wanted)) continue;
            var names = resources.list(of_kind.inner() orelse continue) orelse continue;
            while (names.next(&visited)) |named| {
                if (!resources.isNamed(named, name)) continue;
                var languages = resources.list(named.inner() orelse continue) orelse continue;
                const language = languages.next(&visited) orelse continue;
                if (language.inner() != null) continue;
                const data = slice(resources.file, @as(u64, resources.base) + language.place, 16) orelse continue;
                const at = resources.offsetOf(std.mem.readInt(u32, data[0..4], .little)) orelse continue;
                return slice(resources.file, at, std.mem.readInt(u32, data[4..8], .little)) orelse continue;
            }
        }
        return null;
    }

    const section_size = 40;

    /// Where the byte is in the file that would be at `place` in memory.
    fn offsetOf(resources: Resources, place: u32) ?usize {
        var sections = resources.sections;
        while (sections.len > 0) : (sections = sections[section_size..]) {
            const start = std.mem.readInt(u32, sections[12..16], .little);
            const size = std.mem.readInt(u32, sections[16..20], .little);
            const offset = std.mem.readInt(u32, sections[20..24], .little);
            if (place < start or place - start >= size) continue;
            const at = @as(u64, offset) + (place - start);
            return if (at < resources.file.len) @intCast(at) else null;
        }
        return null;
    }

    const Entry = struct {
        name: u32,
        place: u32,

        const flag = 0x8000_0000;

        /// The place of the list that the entry leads to, or null when it leads to a resource.
        fn inner(entry: Entry) ?u32 {
            return if (entry.place & flag != 0) entry.place & ~@as(u32, flag) else null;
        }
    };

    const List = struct {
        rest: []const u8,

        fn next(entries: *List, visited: *usize) ?Entry {
            if (entries.rest.len == 0 or visited.* == most_visited) return null;
            visited.* += 1;
            defer entries.rest = entries.rest[8..];
            return .{ .name = std.mem.readInt(u32, entries.rest[0..4], .little), .place = std.mem.readInt(u32, entries.rest[4..8], .little) };
        }
    };

    fn list(resources: Resources, place: u32) ?List {
        const head = slice(resources.file, @as(u64, resources.base) + place, 16) orelse return null;
        const count = @as(u64, std.mem.readInt(u16, head[12..14], .little)) + std.mem.readInt(u16, head[14..16], .little);
        if (count > most_entries) return null;
        return .{ .rest = slice(resources.file, @as(u64, resources.base) + place + 16, count * 8) orelse return null };
    }

    /// Whether the entry has the name `name`, in ASCII. One known by a number has none.
    fn isNamed(resources: Resources, entry: Entry, name: []const u8) bool {
        if (entry.name & Entry.flag == 0) return false;
        const at = @as(u64, resources.base) + (entry.name & ~@as(u32, Entry.flag));
        const size = slice(resources.file, at, 2) orelse return false;
        if (std.mem.readInt(u16, size[0..2], .little) != name.len) return false;
        const written = slice(resources.file, at + 2, name.len * 2) orelse return false;
        for (name, 0..) |character, index| {
            if (written[index * 2 + 1] != 0 or std.ascii.toLower(written[index * 2]) != std.ascii.toLower(character)) return false;
        }
        return true;
    }
};

fn slice(bytes: []const u8, at: u64, size: u64) ?[]const u8 {
    if (at > bytes.len or size > bytes.len - at) return null;
    return bytes[@intCast(at)..][0..@intCast(size)];
}

const testing = std.testing;

/// A resource for a file that a test makes.
pub const Member = struct { kind: []const u8, name: []const u8, data: []const u8 };

/// The bytes of a library that holds `members` and no code, made by hand.
pub fn build(arena: Allocator, members: []const Member) Allocator.Error![]u8 {
    const headers = 512;
    const memory_place = 0x1000;
    var body: std.ArrayList(u8) = .empty;
    // A list of one type for each, each with a list of one name, each with a list of one language.
    const first_size = 16 + 8 * members.len;
    const each = 16 + 8 + 16 + 8 + 16;
    try body.appendNTimes(arena, 0, first_size + each * members.len);
    std.mem.writeInt(u16, body.items[12..14], @intCast(members.len), .little);
    for (members, 0..) |member, index| {
        const names = first_size + each * index;
        const languages = names + 24;
        const leaf = languages + 24;
        const kind_at = try appendName(arena, &body, member.kind);
        const name_at = try appendName(arena, &body, member.name);
        try body.appendNTimes(arena, 0, std.mem.alignForward(usize, body.items.len, 4) - body.items.len);
        const data_at = body.items.len;
        try body.appendSlice(arena, member.data);
        writeEntry(body.items[16 + 8 * index ..][0..8], Resources.Entry.flag | kind_at, Resources.Entry.flag | names);
        std.mem.writeInt(u16, body.items[names + 12 ..][0..2], 1, .little);
        writeEntry(body.items[names + 16 ..][0..8], Resources.Entry.flag | name_at, Resources.Entry.flag | languages);
        std.mem.writeInt(u16, body.items[languages + 14 ..][0..2], 1, .little);
        writeEntry(body.items[languages + 16 ..][0..8], 1033, leaf);
        writeEntry(body.items[leaf..][0..8], memory_place + data_at, member.data.len);
    }
    var file: std.ArrayList(u8) = .empty;
    try file.appendNTimes(arena, 0, headers);
    const start = 64;
    const head = file.items;
    @memcpy(head[0..2], "MZ");
    std.mem.writeInt(u32, head[60..64], start, .little);
    @memcpy(head[start..][0..4], "PE\x00\x00");
    std.mem.writeInt(u16, head[start + 6 ..][0..2], 1, .little);
    std.mem.writeInt(u16, head[start + 20 ..][0..2], 224, .little);
    const optional = head[start + 24 ..][0..224];
    std.mem.writeInt(u16, optional[0..2], 0x10b, .little);
    std.mem.writeInt(u32, optional[92..96], 16, .little);
    writeEntry(optional[112..120], memory_place, body.items.len);
    const section = head[start + 24 + 224 ..][0..40];
    @memcpy(section[0..5], ".rsrc");
    writeEntry(section[8..16], body.items.len, memory_place);
    writeEntry(section[16..24], body.items.len, headers);
    try file.appendSlice(arena, body.items);
    return file.items;
}

fn writeEntry(out: *[8]u8, first: usize, second: usize) void {
    std.mem.writeInt(u32, out[0..4], @intCast(first), .little);
    std.mem.writeInt(u32, out[4..8], @intCast(second), .little);
}

fn appendName(arena: Allocator, body: *std.ArrayList(u8), name: []const u8) Allocator.Error!usize {
    const at = body.items.len;
    try body.appendSlice(arena, &.{ @intCast(name.len), 0 });
    for (name) |character| try body.appendSlice(arena, &.{ character, 0 });
    return at;
}

const sample = [_]Member{
    .{ .kind = "PNG", .name = "SKY", .data = "a picture" },
    .{ .kind = "TEXT", .name = "SKY", .data = "some words" },
    .{ .kind = "WAVE", .name = "CLICK.WAV", .data = "a sound" },
};

test "resources are found by their type and name" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const resources = (try Resources.open(try build(memory.allocator(), &sample))).?;
    try testing.expectEqualStrings("a picture", resources.find("PNG", "sky").?);
    try testing.expectEqualStrings("some words", resources.find("text", "SKY").?);
    try testing.expectEqualStrings("a sound", resources.find(null, "click.wav").?);
    try testing.expectEqual(null, resources.find("PNG", "CLICK.WAV"));
    try testing.expectEqual(null, resources.find(null, "SK"));
    try testing.expectError(error.NotAProgram, Resources.open("MZ, and no more"));
    try testing.expectError(error.NotAProgram, Resources.open(&([_]u8{ 0x7f, 'E', 'L', 'F' } ++ @as([80]u8, @splat(0)))));
}

test "a library without resources has none" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const file = try build(memory.allocator(), &sample);
    @memset(file[64 + 24 + 112 ..][0..8], 0);
    try testing.expectEqual(null, try Resources.open(file));
}

test "made-up libraries never crash the reader" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const file = try build(memory.allocator(), &sample);
    const copy = try memory.allocator().dupe(u8, file);
    var random: std.Random.DefaultPrng = .init(26);
    const r = random.random();
    const parts = [_][2]usize{ .{ 0, 360 }, .{ 512, file.len - 512 } };
    for (0..20_000) |_| {
        @memcpy(copy, file);
        for (0..r.intRangeAtMost(usize, 1, 6)) |_| {
            const part = parts[r.uintLessThan(usize, parts.len)];
            copy[part[0] + r.uintLessThan(usize, part[1])] = switch (r.uintLessThan(u8, 3)) {
                0 => 0xff,
                1 => 0x80,
                else => r.int(u8),
            };
        }
        const cut = if (r.uintLessThan(u8, 8) == 0) r.uintAtMost(usize, copy.len) else copy.len;
        const opened = Resources.open(copy[0..cut]) catch continue;
        if (opened) |resources| for (sample) |member| {
            if (resources.find(null, member.name)) |data| try testing.expect(data.len <= cut);
        };
    }
}
