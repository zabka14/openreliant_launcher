//! Unpacking the archives the launcher gets, a `.zip` or a `.tar.gz`, from a download or from the
//! player. An archive isn't trusted: an entry that would land outside the folder, or that isn't a
//! plain file or a folder, refuses all of it, and so does one that is damaged.

const std = @import("std");
const Io = std.Io;
const flate = std.compress.flate;
const Crc32 = std.hash.Crc32;

const stand_in_archive = @import("stand_in_archive.zig");
const tar = @import("tar.zig");

pub const Kind = enum {
    zip,
    tar_gz,

    /// The kind of the archive in `file`, by its first bytes and not by its name. Null when it is
    /// neither.
    pub fn of(io: Io, file: Io.File) Io.File.ReadPositionalError!?Kind {
        var start: [4]u8 = undefined;
        const read = start[0..try file.readPositionalAll(io, &start, 0)];
        if (std.mem.eql(u8, read, &std.zip.local_file_header_sig)) return .zip;
        if (std.mem.startsWith(u8, read, &.{ 0x1f, 0x8b })) return .tar_gz;
        return null;
    }
};

/// The extensions of the archives, without their first dot and split by semicolons, as the system's
/// dialogs take them.
pub const extensions = "zip;tar.gz;tgz";

/// Whether the file at `path` is one that the player means as an archive: it is one by its first
/// bytes, or by its name, which a damaged one still has.
pub fn isMeant(io: Io, path: []const u8) Io.Cancelable!bool {
    var known = std.mem.tokenizeScalar(u8, extensions, ';');
    while (known.next()) |extension| {
        if (!std.ascii.endsWithIgnoreCase(path, extension)) continue;
        if (std.mem.endsWith(u8, path[0 .. path.len - extension.len], ".")) return true;
    }
    const file = Io.Dir.cwd().openFile(io, path, .{}) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => false,
    };
    defer file.close(io);
    const kind = Kind.of(io, file) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        else => false,
    };
    return kind != null;
}

/// What an archive may hold at most, so that a hostile one doesn't fill the disk.
pub const Limits = struct {
    entries: usize = 20_000,
    /// The size of all the files together.
    bytes: u64,
};

pub const Error = error{
    /// It is neither a `.zip` nor a `.tar.gz`.
    NotAnArchive,
    /// It ends early, a checksum doesn't match, or it holds something no archive should.
    DamagedArchive,
    /// An entry would land outside the folder, isn't a file or a folder, or has a name that Windows
    /// takes for something else.
    UnsafeArchive,
    ArchiveTooLarge,
} || Io.File.Reader.Error || Io.File.ReadPositionalError || Io.File.OpenError || Io.File.Writer.Error || Io.Dir.CreateDirPathOpenError;

/// Unpacks the archive in `file` in the folder `to`, which should be empty and the caller's own: an
/// archive that is refused may leave some of its files there.
pub fn unpack(io: Io, file: Io.File, to: Io.Dir, limits: Limits) Error!void {
    var unpacker: Unpacker = .{ .io = io, .to = to, .left = limits };
    const kind = try Kind.of(io, file) orelse return error.NotAnArchive;
    var buffer: [64 * 1024]u8 = undefined;
    var in = file.reader(io, &buffer);
    switch (kind) {
        .zip => try unpacker.zip(&in),
        .tar_gz => try unpacker.tarGz(&in),
    }
}

const Unpacker = struct {
    io: Io,
    to: Io.Dir,
    left: Limits,
    path_buffer: [Io.Dir.max_path_bytes]u8 = undefined,
    write_buffer: [16 * 1024]u8 = undefined,

    fn zip(unpacker: *Unpacker, in: *Io.File.Reader) Error!void {
        const size = in.getSize() catch |err| return readError(in, err);
        const end = std.zip.EndRecord.findFile(in) catch |err| return readError(in, err);
        // It has over 65534 entries, or its directory is past 4 GB.
        if (end.need_zip64()) return error.ArchiveTooLarge;
        var entries = std.zip.Iterator.init(in) catch |err| return readError(in, err);
        while (true) {
            try checkHeader(&entries);
            const entry = (entries.next() catch |err| return readError(in, err)) orelse break;
            // The system takes no place in a file that is higher than the highest signed number.
            if (entry.file_offset > size) return error.DamagedArchive;
            var name_buffer: [std.math.maxInt(u16)]u8 = undefined;
            // Some programs write a Windows separator.
            const name = entry.getFilename(in, &name_buffer, .{ .allow_backslashes = true }) catch |err| return switch (err) {
                error.ZipBadFilename => error.UnsafeArchive,
                else => |other| readError(in, other),
            };
            const path = try unpacker.enter(name, entry.uncompressed_size);
            if (std.mem.endsWith(u8, name, "/")) {
                if (entry.uncompressed_size != 0) return error.DamagedArchive;
                try unpacker.makeFolder(path);
                continue;
            }
            const file = try unpacker.create(path, false);
            defer file.close(unpacker.io);
            var out = file.writer(unpacker.io, &unpacker.write_buffer);
            var hash_buffer: [4096]u8 = undefined;
            var hashed = out.interface.hashed(Crc32.init(), &hash_buffer);
            entry.extractTo(in, &hashed.writer) catch |err| return switch (err) {
                error.WriteFailed => out.err.?,
                else => |other| readError(in, other),
            };
            hashed.writer.flush() catch return out.err.?;
            out.interface.flush() catch return out.err.?;
            // The standard library doesn't check it.
            if (hashed.hasher.final() != entry.crc32) return error.DamagedArchive;
        }
    }

    /// Refuses the header that the standard library is about to read when its lengths would make the
    /// library crash: it adds them up in 16 bits.
    fn checkHeader(entries: *std.zip.Iterator) Error!void {
        if (entries.cd_record_index == entries.cd_record_count) return;
        const in = entries.input;
        in.seekTo(entries.cd_zip_offset + entries.cd_record_offset) catch |err| return readError(in, err);
        const header = in.interface.takeStruct(std.zip.CentralDirectoryFileHeader, .little) catch |err| return readError(in, err);
        const length = @sizeOf(std.zip.CentralDirectoryFileHeader) + @as(u32, header.filename_len) + header.extra_len + header.comment_len;
        if (length > std.math.maxInt(u16)) return error.DamagedArchive;
    }

    fn tarGz(unpacker: *Unpacker, in: *Io.File.Reader) Error!void {
        var window: [flate.max_window_len]u8 = undefined;
        var decompress: flate.Decompress = .init(&in.interface, .gzip, &window);
        var hash_buffer: [16 * 1024]u8 = undefined;
        var hashed = decompress.reader.hashed(Crc32.init(), &hash_buffer);
        var entries: tar.Reader = .{ .in = &hashed.reader };
        while (entries.next() catch |err| return switch (err) {
            error.UnsupportedEntry => error.UnsafeArchive,
            else => |other| readError(in, other),
        }) |entry| {
            const path = try unpacker.enter(entry.name, entry.size);
            switch (entry.kind) {
                .folder => try unpacker.makeFolder(path),
                .file => {
                    const file = try unpacker.create(path, entry.executable);
                    defer file.close(unpacker.io);
                    var out = file.writer(unpacker.io, &unpacker.write_buffer);
                    entries.stream(&out.interface) catch |err| return switch (err) {
                        error.WriteFailed => out.err.?,
                        else => |other| readError(in, other),
                    };
                    out.interface.flush() catch return out.err.?;
                },
            }
        }
        // What follows the last entry, up to the checksum, which the standard library reads but
        // doesn't check.
        _ = hashed.reader.discardRemaining() catch |err| return readError(in, err);
        if (hashed.hasher.final() != decompress.container_metadata.gzip.crc) return error.DamagedArchive;
    }

    /// Counts an entry, and returns its path from the folder. An empty one is the folder itself.
    fn enter(unpacker: *Unpacker, name: []const u8, size: u64) Error![]const u8 {
        if (unpacker.left.entries == 0 or size > unpacker.left.bytes) return error.ArchiveTooLarge;
        unpacker.left.entries -= 1;
        unpacker.left.bytes -= size;
        return safePath(&unpacker.path_buffer, name) orelse error.UnsafeArchive;
    }

    fn makeFolder(unpacker: *Unpacker, path: []const u8) Error!void {
        if (path.len > 0) unpacker.to.createDirPath(unpacker.io, path) catch |err| return switch (err) {
            // Another entry of that name is a file.
            error.NotDir, error.PathAlreadyExists => error.DamagedArchive,
            else => |other| other,
        };
    }

    /// Creates the file at `path`, and the folders it is in. Two entries of the same name refuse the
    /// archive: which of the two is meant can't be known.
    fn create(unpacker: *Unpacker, path: []const u8, executable: bool) Error!Io.File {
        if (path.len == 0) return error.UnsafeArchive;
        if (std.fs.path.dirnamePosix(path)) |folder| try unpacker.makeFolder(folder);
        return unpacker.to.createFile(unpacker.io, path, .{
            .exclusive = true,
            .permissions = if (executable) .executable_file else .default_file,
        }) catch |err| switch (err) {
            error.PathAlreadyExists => error.DamagedArchive,
            else => |other| other,
        };
    }
};

/// Why reading the archive stopped: the disk's own reason when it has one, and otherwise what the
/// archive holds is wrong.
fn readError(in: *const Io.File.Reader, err: anyerror) Error {
    if (in.err) |reason| return reason;
    return if (err == error.Canceled) error.Canceled else error.DamagedArchive;
}

/// The path that the entry `name` has in the folder, with forward slashes and without what doesn't
/// count, such as `./`. Null when it isn't safe on every system the launcher runs on.
fn safePath(buffer: []u8, name: []const u8) ?[]const u8 {
    if (name.len == 0 or name[0] == '/' or name.len > buffer.len) return null;
    var length: usize = 0;
    var parts = std.mem.tokenizeScalar(u8, name, '/');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, ".")) continue;
        if (!isSafeName(part)) return null;
        if (length > 0) {
            buffer[length] = '/';
            length += 1;
        }
        @memcpy(buffer[length..][0..part.len], part);
        length += part.len;
    }
    return buffer[0..length];
}

/// Whether a file or a folder can have this name on every system the launcher runs on, and nothing
/// takes it for something else.
pub fn isSafeName(name: []const u8) bool {
    // What the systems take at most.
    if (name.len > 255) return false;
    if (!std.unicode.utf8ValidateSlice(name)) return false;
    for (name) |byte| switch (byte) {
        // A colon names a drive or a stream of a file on Windows.
        0...0x1f, 0x7f, '\\', ':', '*', '?', '"', '<', '>', '|' => return false,
        else => {},
    };
    // Windows drops them from the end of a name: `.. ` would be `..`.
    switch (name[name.len - 1]) {
        '.', ' ' => return false,
        else => {},
    }
    // The devices of Windows, whatever the extension.
    const base = std.mem.trimEnd(u8, name[0 .. std.mem.findScalar(u8, name, '.') orelse name.len], " ");
    for ([_][]const u8{ "con", "prn", "aux", "nul", "conin$", "conout$" }) |device| if (std.ascii.eqlIgnoreCase(base, device)) return false;
    if (base.len == 4 and base[3] >= '0' and base[3] <= '9') {
        for ([_][]const u8{ "com", "lpt" }) |device| if (std.ascii.eqlIgnoreCase(base[0..3], device)) return false;
    }
    return true;
}

const testing = std.testing;
const Entry = stand_in_archive.Entry;

/// An archive in a temporary folder, and an empty folder to unpack it in.
const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    to: Io.Dir,

    fn create() !Fixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const to = try tmp.dir.createDirPathOpen(testing.io, "in/to", .{});
        return .{ .memory = .init(testing.allocator), .tmp = tmp, .to = to };
    }

    fn destroy(fixture: *Fixture) void {
        fixture.to.close(testing.io);
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn unpackBytes(fixture: *Fixture, bytes: []const u8, limits: Limits) !void {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "archive", .data = bytes });
        const file = try fixture.tmp.dir.openFile(testing.io, "archive", .{});
        defer file.close(testing.io);
        try unpack(testing.io, file, fixture.to, limits);
    }

    fn unpackEntries(fixture: *Fixture, kind: Kind, entries: []const Entry, limits: Limits) !void {
        try fixture.unpackBytes(try stand_in_archive.make(fixture.memory.allocator(), kind, entries), limits);
    }

    fn read(fixture: *Fixture, path: []const u8) ![]const u8 {
        return fixture.to.readFileAlloc(testing.io, path, fixture.memory.allocator(), .unlimited);
    }
};

const roomy: Limits = .{ .bytes = 1024 * 1024 };

test "both kinds of archive are unpacked with their folders" {
    const long: [100_000]u8 = @splat(0x77);
    for (std.enums.values(Kind)) |kind| {
        var fixture: Fixture = try .create();
        defer fixture.destroy();
        try fixture.unpackEntries(kind, &.{
            .{ .name = "top/" },
            .{ .name = "top/notes.txt", .data = "notes" },
            .{ .name = "top/deep/er/long.txt", .data = &long },
            .{ .name = "./top/empty" },
            .{ .name = "top/tool", .data = "run", .executable = true },
        }, roomy);
        try testing.expectEqualStrings("notes", try fixture.read("top/notes.txt"));
        try testing.expectEqualStrings(&long, try fixture.read("top/deep/er/long.txt"));
        try testing.expectEqualStrings("", try fixture.read("top/empty"));
        if (kind == .tar_gz and Io.File.Permissions.has_executable_bit) {
            try testing.expect((try fixture.to.statFile(testing.io, "top/tool", .{})).permissions.toMode() & 0o100 != 0);
            try testing.expect((try fixture.to.statFile(testing.io, "top/notes.txt", .{})).permissions.toMode() & 0o100 == 0);
        }
    }
}

test "an entry that would land outside the folder refuses the archive" {
    for (std.enums.values(Kind)) |kind| {
        for ([_][]const u8{
            "../out.txt",      "top/../../out.txt", "/out.txt",      "..",
            "C:/out.txt",      "C:out.txt",         "top/.. /out",   "top/.../out",
            "top/file:stream", "top/nul",           "top/Com1.txt",  "top/\x01",
            "top/what?",       "top/../out.txt",    "//host/out/it", "top/end.",
        }) |name| {
            var fixture: Fixture = try .create();
            defer fixture.destroy();
            try testing.expectError(error.UnsafeArchive, fixture.unpackEntries(kind, &.{.{ .name = name, .data = "out" }}, roomy));
            try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "in/out.txt", .{}));
            try testing.expectError(error.FileNotFound, fixture.to.access(testing.io, "out.txt", .{}));
        }
    }
    // Longer than a name can be.
    const long: [256]u8 = @splat('n');
    var named: Fixture = try .create();
    defer named.destroy();
    for (std.enums.values(Kind)) |kind| {
        try testing.expectError(error.UnsafeArchive, named.unpackEntries(kind, &.{.{ .name = &long, .data = "out" }}, roomy));
    }
    // Written the Windows way.
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try testing.expectError(error.UnsafeArchive, fixture.unpackEntries(.zip, &.{.{ .name = "..\\out.txt" }}, roomy));
    try testing.expectError(error.FileNotFound, fixture.tmp.dir.access(testing.io, "in/out.txt", .{}));
}

test "a link refuses the archive" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try testing.expectError(error.UnsafeArchive, fixture.unpackEntries(.tar_gz, &.{
        .{ .name = "top/link", .link = "../.." },
        .{ .name = "top/link/out.txt", .data = "out" },
    }, roomy));
}

test "an archive that holds too much is refused before it is written" {
    for (std.enums.values(Kind)) |kind| {
        var fixture: Fixture = try .create();
        defer fixture.destroy();
        const entries: []const Entry = &.{ .{ .name = "one", .data = "12345" }, .{ .name = "two", .data = "12345" } };
        try testing.expectError(error.ArchiveTooLarge, fixture.unpackEntries(kind, entries, .{ .bytes = 9 }));
        try testing.expectError(error.FileNotFound, fixture.to.access(testing.io, "two", .{}));
        try fixture.to.deleteFile(testing.io, "one");
        try testing.expectError(error.ArchiveTooLarge, fixture.unpackEntries(kind, entries, .{ .bytes = 100, .entries = 1 }));
    }
}

test "a damaged archive is refused" {
    for (std.enums.values(Kind)) |kind| {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        defer memory.deinit();
        const entries: []const Entry = &.{ .{ .name = "top/one", .data = "one and more" }, .{ .name = "top/two", .data = "two and more" } };
        const whole = try stand_in_archive.make(memory.allocator(), kind, entries);

        // Cut anywhere after the bytes that tell its kind.
        for ([_]usize{ 5, 12, whole.len / 2, whole.len - 9, whole.len - 1 }) |length| {
            var fixture: Fixture = try .create();
            defer fixture.destroy();
            try testing.expectError(error.DamagedArchive, fixture.unpackBytes(whole[0..length], roomy));
        }
        // A checksum that isn't its data's.
        const changed = try memory.allocator().dupe(u8, whole);
        const checksum = switch (kind) {
            .zip => std.mem.findPos(u8, changed, 0, &std.zip.central_file_header_sig).? + 16,
            .tar_gz => changed.len - 8,
        };
        changed[checksum] ^= 1;
        // The header before the file's data has it too.
        if (kind == .zip) changed[14] ^= 1;
        var fixture: Fixture = try .create();
        defer fixture.destroy();
        try testing.expectError(error.DamagedArchive, fixture.unpackBytes(changed, roomy));

        var twice: Fixture = try .create();
        defer twice.destroy();
        try testing.expectError(error.DamagedArchive, twice.unpackEntries(kind, &.{ .{ .name = "one" }, .{ .name = "one" } }, roomy));
        // A file that is a folder too.
        try testing.expectError(error.DamagedArchive, twice.unpackEntries(kind, &.{ .{ .name = "both" }, .{ .name = "both/one" } }, roomy));
    }
}

test "a tar with sizes that no file has is refused" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const huge = [_]u8{ 0x80, 0, 0, 0 } ++ @as([8]u8, @splat(0xff));
    for ([_]stand_in_archive.TarHeader{
        .{ .name = "top/file", .size = huge },
        // The entries that describe the next one: a long name, a long link, and attributes.
        .{ .kind = 'L', .size = huge },
        .{ .kind = 'K', .size = huge },
        .{ .kind = 'x', .size = huge },
        .{ .kind = 'g', .size = huge },
        .{ .kind = 'x', .size = "00000000035 ".*, .data = "29 size=18446744073709551615\n" },
        // As large as a size can be, and more than the archive holds.
        .{ .kind = 'x', .size = "00000000034 ".*, .data = "28 size=9223372036854775807\n" },
        .{ .kind = 'g', .size = "777777777777".* },
    }) |header| {
        var fixture: Fixture = try .create();
        defer fixture.destroy();
        const bytes = try stand_in_archive.tarOf(arena, &.{ header, .{ .name = "top/next" } });
        const result = fixture.unpackBytes(bytes, roomy);
        try testing.expect(result == error.DamagedArchive or result == error.ArchiveTooLarge or result == error.UnsafeArchive);
    }
}

test "a zip with sizes and places that no file has is refused" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const entries: []const Entry = &.{ .{ .name = "top/one", .data = "one" }, .{ .name = "top/two", .data = "two" } };
    const whole = try stand_in_archive.make(arena, .zip, entries);
    const directory = std.mem.findPos(u8, whole, 0, &std.zip.central_file_header_sig).?;
    const end = whole.len - @sizeOf(std.zip.EndRecord);
    for ([_]struct { usize, []const u8 }{
        // The lengths of a name, of what follows it and of a comment, which are over 65535 together.
        .{ directory + 28, &@as([6]u8, @splat(0xff)) },
        .{ directory + 30, &.{ 0, 0, 0xff, 0xff } },
        // Where a file is, and where the directory is.
        .{ directory + 42, &.{ 0xfe, 0xff, 0xff, 0xff } },
        .{ end + 16, &.{ 0xfe, 0xff, 0xff, 0xff } },
        .{ end + 12, &.{ 0xfe, 0xff, 0xff, 0xff } },
    }) |change| {
        const at, const bytes = change;
        const changed = try arena.dupe(u8, whole);
        @memcpy(changed[at..][0..bytes.len], bytes);
        var fixture: Fixture = try .create();
        defer fixture.destroy();
        try testing.expectError(error.DamagedArchive, fixture.unpackBytes(changed, roomy));
    }
    // The end says that the places are elsewhere, in records of 64 bits.
    const changed = try arena.dupe(u8, whole);
    @memset(changed[end + 16 ..][0..4], 0xff);
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    try testing.expectError(error.ArchiveTooLarge, fixture.unpackBytes(changed, roomy));

    // The header of a file has a place of 64 bits after the name.
    const one = try stand_in_archive.make(arena, .zip, entries[0..1]);
    const header = std.mem.findPos(u8, one, 0, &std.zip.central_file_header_sig).?;
    const field = [_]u8{ 1, 0, 8, 0 } ++ @as([8]u8, @splat(0xff));
    const far = try std.mem.concat(arena, u8, &.{ one[0 .. one.len - @sizeOf(std.zip.EndRecord)], &field, one[one.len - @sizeOf(std.zip.EndRecord) ..] });
    far[header + 30] = field.len;
    @memset(far[header + 42 ..][0..4], 0xff);
    far[far.len - 10] += field.len;
    try testing.expectError(error.DamagedArchive, fixture.unpackBytes(far, roomy));
}

test "a file that is no archive is told apart" {
    var fixture: Fixture = try .create();
    defer fixture.destroy();
    for ([_][]const u8{ "", "PK", "Rar!\x1a\x07", "MZ and the rest" }) |bytes| {
        try testing.expectError(error.NotAnArchive, fixture.unpackBytes(bytes, roomy));
    }
}
