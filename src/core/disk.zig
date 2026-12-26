//! What the standard library doesn't do with a disk: tell how much room it has, tell a folder from the
//! others, tell where another disk starts, tell a disc, and wait on the programs that keep a folder from being moved.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// What the file `path` of `folder` holds, as `readFileAlloc` gives it. That one asks for the file's size
/// and ignores every error of the answer, a cancel too, which the system tells only once: the job then
/// goes on. Every job reads whole files with this.
pub fn readFile(io: Io, folder: Io.Dir, path: []const u8, gpa: Allocator, limit: Io.Limit) Io.Dir.ReadFileAllocError![]u8 {
    var file = try folder.openFile(io, path, .{ .allow_directory = builtin.os.tag != .windows });
    defer file.close(io);
    var reader = file.reader(io, &.{});
    // The reader keeps the size.
    _ = reader.getSize() catch |err| if (err == error.Canceled) return error.Canceled;
    // Unlike `allocRemaining`, this refuses a file that just reaches the limit, as `readFileAlloc` does.
    return reader.interface.allocRemainingAlignedSentinel(gpa, limit, .of(u8), null) catch |err| switch (err) {
        error.ReadFailed => reader.err.?,
        else => |other| other,
    };
}

/// The bytes the user can still write on the disk that holds the folder `path`, or null when the
/// system doesn't say. `path` must exist.
pub fn free(gpa: Allocator, path: []const u8) Allocator.Error!?u64 {
    if (builtin.os.tag == .windows) {
        const wide = std.unicode.wtf8ToWtf16LeAllocZ(gpa, path) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            error.InvalidWtf8 => return null,
        };
        defer gpa.free(wide);
        var available: u64 = undefined;
        return if (GetDiskFreeSpaceExW(wide, &available, null, null) != 0) available else null;
    }
    const narrow = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(narrow);
    var status: Status = undefined;
    if (statvfs(narrow, &status) != 0) return null;
    return @as(u64, status.available) *| status.unit;
}

/// Whether `folder`, which is in `parent`, is where another disk starts. Both are open. On Windows such
/// a folder is a link, or has no folder above it, so this is always false.
pub fn isMount(parent: Io.Dir, folder: Io.Dir) !bool {
    switch (builtin.os.tag) {
        .windows => return false,
        .linux => {
            const above = try statx(parent);
            const inside = try statx(folder);
            // Linux tells since its version 5.8, and a disk that is there twice only this way.
            if (inside.attributes_mask.MOUNT_ROOT) return inside.attributes.MOUNT_ROOT;
            return inside.dev_major != above.dev_major or inside.dev_minor != above.dev_minor;
        },
        else => {
            var above: std.c.Stat = undefined;
            var inside: std.c.Stat = undefined;
            if (std.c.fstat(parent.handle, &above) != 0 or std.c.fstat(folder.handle, &inside) != 0) return error.Unexpected;
            return above.dev != inside.dev;
        },
    }
}

/// What tells a folder from every other one, however its path is written.
pub const Identity = struct { disk: u64, folder: u64 };

pub fn identify(folder: Io.Dir) !Identity {
    switch (builtin.os.tag) {
        .windows => {
            var about: FileInformation = undefined;
            if (GetFileInformationByHandle(folder.handle, &about) == 0) return error.Unexpected;
            return .{ .disk = about.volume, .folder = @as(u64, about.index_high) << 32 | about.index_low };
        },
        .linux => {
            const about = try statx(folder);
            return .{ .disk = @as(u64, about.dev_major) << 32 | about.dev_minor, .folder = about.ino };
        },
        else => {
            var about: std.c.Stat = undefined;
            if (std.c.fstat(folder.handle, &about) != 0) return error.Unexpected;
            return .{ .disk = @as(u32, @bitCast(about.dev)), .folder = about.ino };
        },
    }
}

/// What tells a folder from every other one there has been, at its path too: its number on its disk,
/// which a later folder can get, and when it was made. The disk isn't in it, since Linux can give a disk
/// another number at each start.
///
/// Linux counts the time in steps of a few milliseconds, so that a folder which takes the place of another
/// within one step can't be told from it. No player is that quick.
pub const Origin = struct {
    folder: u64,
    /// In the system's own count.
    born: u64,

    /// Null when the text isn't one that `format` writes.
    pub fn parse(text: []const u8) ?Origin {
        const cut = std.mem.cutScalar(u8, text, '-') orelse return null;
        return .{
            .folder = std.fmt.parseInt(u64, cut[0], 16) catch return null,
            .born = std.fmt.parseInt(u64, cut[1], 16) catch return null,
        };
    }

    pub fn format(origin: Origin, writer: *Io.Writer) Io.Writer.Error!void {
        try writer.print("{x}-{x}", .{ origin.folder, origin.born });
    }
};

/// Null when the disk doesn't say when the folder was made.
pub fn originOf(folder: Io.Dir) ?Origin {
    switch (builtin.os.tag) {
        .windows => {
            var about: FileInformation = undefined;
            if (GetFileInformationByHandle(folder.handle, &about) == 0) return null;
            return known(@as(u64, about.index_high) << 32 | about.index_low, @as(u64, about.created[1]) << 32 | about.created[0]);
        },
        .linux => {
            const about = statx(folder) catch return null;
            return if (about.mask.BTIME) known(about.ino, nanoseconds(about.btime.sec, about.btime.nsec)) else null;
        },
        else => {
            var about: std.c.Stat = undefined;
            if (std.c.fstat(folder.handle, &about) != 0) return null;
            const born = about.birthtime();
            return known(about.ino, nanoseconds(born.sec, born.nsec));
        },
    }
}

/// The origin of the folder at `path`, or null when there is none to tell.
pub fn originAt(io: Io, path: []const u8) Io.Cancelable!?Origin {
    const folder = Io.Dir.cwd().openDir(io, path, .{}) catch |err| return if (err == error.Canceled) error.Canceled else null;
    defer folder.close(io);
    return originOf(folder);
}

/// A disk that keeps neither gives zero.
fn known(folder: u64, born: u64) ?Origin {
    return if (folder == 0 or born == 0) null else .{ .folder = folder, .born = born };
}

fn nanoseconds(seconds: i64, rest: anytype) u64 {
    return @as(u64, @bitCast(seconds)) *% std.time.ns_per_s +% @as(u64, @intCast(rest));
}

fn statx(folder: Io.Dir) !std.os.linux.Statx {
    const linux = std.os.linux;
    var stat: linux.Statx = undefined;
    if (linux.errno(linux.statx(folder.handle, "", linux.AT.EMPTY_PATH, .{ .TYPE = true, .INO = true, .BTIME = true }, &stat)) != .SUCCESS) return error.Unexpected;
    return stat;
}

/// Whether an open file is on a CD or a DVD, or on an image of one that the system shows as a disk. Also
/// when the system doesn't say, for a caller that keeps away from discs.
pub fn isOptical(file: Io.File) bool {
    switch (builtin.os.tag) {
        .windows => {
            const windows = std.os.windows;
            var status: windows.IO_STATUS_BLOCK = undefined;
            var device: windows.FILE.FS_DEVICE_INFORMATION = undefined;
            if (windows.ntdll.NtQueryVolumeInformationFile(file.handle, &status, &device, @sizeOf(@TypeOf(device)), .Device) != .SUCCESS) return true;
            return switch (device.DeviceType.FileDevice) {
                .CD_ROM, .CD_ROM_FILE_SYSTEM, .DVD => true,
                else => false,
            };
        },
        .linux => {
            const linux = std.os.linux;
            var status: extern struct { kind: c_long, rest: [248]u8 } = undefined;
            if (linux.errno(linux.syscall2(.fstatfs, @intCast(file.handle), @intFromPtr(&status))) != .SUCCESS) return true;
            const iso9660 = 0x9660;
            const udf = 0x15013346;
            return status.kind == iso9660 or status.kind == udf;
        },
        else => {
            var status: DiskStatus = undefined;
            if (fstatfs(file.handle, &status) != 0) return true;
            const kind = std.mem.sliceTo(&status.kind, 0);
            return std.mem.eql(u8, kind, "cd9660") or std.mem.eql(u8, kind, "udf");
        },
    }
}

/// How long `move` waits, at most.
const move_tries = 40;
const move_wait: Io.Duration = .fromMilliseconds(250);

/// Moves the folder `from` to `to`, on the same disk. Windows doesn't move a folder while a program
/// has a file of it open, such as an antivirus that looks at files which were just written, or while
/// a program in it ends: it is tried again for a while.
pub fn move(io: Io, from: []const u8, to: []const u8) Io.Dir.RenameError!void {
    const cwd = Io.Dir.cwd();
    var tries: usize = 1;
    while (true) : (tries += 1) {
        return cwd.rename(from, cwd, to, io) catch |err| switch (err) {
            error.AccessDenied, error.PermissionDenied, error.FileBusy, error.AntivirusInterference => {
                if (builtin.os.tag != .windows or tries == move_tries) return err;
                try io.sleep(move_wait, .awake);
                continue;
            },
            else => return err,
        };
    }
}

/// Moves the file, the folder or the link `from` to `to` as `move` does, and never over something that
/// is there.
pub fn moveNew(io: Io, from: []const u8, to: []const u8) Io.Dir.RenamePreserveError!void {
    const cwd = Io.Dir.cwd();
    var tries: usize = 1;
    while (true) : (tries += 1) {
        return cwd.renamePreserve(from, cwd, to, io) catch |err| switch (err) {
            error.AccessDenied, error.PermissionDenied, error.FileBusy, error.AntivirusInterference => {
                // Windows says so of a folder that is there too.
                if (isThere(io, to)) return error.PathAlreadyExists;
                if (builtin.os.tag != .windows or tries == move_tries) return err;
                try io.sleep(move_wait, .awake);
                continue;
            },
            // Some disks can't look and move at once.
            error.OperationUnsupported => return if (isThere(io, to)) error.PathAlreadyExists else cwd.rename(from, cwd, to, io),
            else => return err,
        };
    }
}

fn isThere(io: Io, path: []const u8) bool {
    return if (Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false })) |_| true else |err| err != error.FileNotFound;
}

extern "kernel32" fn GetDiskFreeSpaceExW(folder: [*:0]const u16, available: *u64, total: ?*u64, all_free: ?*u64) callconv(.winapi) c_int;

extern "kernel32" fn GetFileInformationByHandle(file: std.os.windows.HANDLE, about: *FileInformation) callconv(.winapi) c_int;

/// The system's `BY_HANDLE_FILE_INFORMATION`.
const FileInformation = extern struct {
    attributes: u32,
    created: [2]u32,
    accessed: [2]u32,
    written: [2]u32,
    volume: u32,
    size_high: u32,
    size_low: u32,
    links: u32,
    index_high: u32,
    index_low: u32,
};

extern "c" fn statvfs(path: [*:0]const u8, status: *Status) c_int;

/// The start of the C library's `struct statvfs` on 64-bit Linux and macOS, with room for its end.
const Status = extern struct {
    block: c_ulong,
    /// The size of what the counts count.
    unit: c_ulong,
    blocks: Count,
    all_free: Count,
    /// For a user without special rights.
    available: Count,
    rest: [128]u8,

    const Count = if (builtin.os.tag.isDarwin()) c_uint else c_ulong;
};

/// The start of macOS's `struct statfs`, with room for its end.
const DiskStatus = extern struct {
    counts: [72]u8 align(8),
    /// The name of the file system.
    kind: [16]u8,
    rest: [2200]u8,
};

/// On Intel the plain name is an older call, with a smaller `struct statfs`.
const fstatfs = @extern(*const fn (file: c_int, status: *DiskStatus) callconv(.c) c_int, .{
    .name = if (builtin.cpu.arch == .x86_64) "fstatfs$INODE64" else "fstatfs",
});

test isOptical {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(io, "file", .{});
    defer file.close(io);
    try std.testing.expect(!isOptical(file));
}

test isMount {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "inside", .default_dir);
    const inside = try tmp.dir.openDir(io, "inside", .{});
    defer inside.close(io);
    try std.testing.expect(!try isMount(tmp.dir, inside));
    if (builtin.os.tag != .linux) return;
    const root = try Io.Dir.cwd().openDir(io, "/", .{});
    defer root.close(io);
    const mounted = try root.openDir(io, "proc", .{});
    defer mounted.close(io);
    try std.testing.expect(try isMount(root, mounted));
}

test identify {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "one", .default_dir);
    try tmp.dir.createDir(io, "two", .default_dir);
    const one = try tmp.dir.openDir(io, "one", .{});
    defer one.close(io);
    const again = try tmp.dir.openDir(io, "two/../one", .{});
    defer again.close(io);
    const two = try tmp.dir.openDir(io, "two", .{});
    defer two.close(io);
    try std.testing.expectEqual(try identify(one), try identify(again));
    try std.testing.expect(!std.meta.eql(try identify(one), try identify(two)));
}

test originOf {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var seen: [6]Origin = undefined;
    // A folder made in the place of one that is gone can get its number.
    for (&seen, 0..) |*origin, index| {
        // Longer than the longest step of the system's clock.
        try io.sleep(.fromMilliseconds(20), .awake);
        try tmp.dir.createDir(io, "one", .default_dir);
        const folder = try tmp.dir.openDir(io, "one", .{});
        defer folder.close(io);
        origin.* = originOf(folder) orelse return error.SkipZigTest;
        for (seen[0..index]) |before| try std.testing.expect(!std.meta.eql(before, origin.*));
        // What is put in it changes nothing.
        try folder.writeFile(io, .{ .sub_path = "file", .data = "" });
        try std.testing.expectEqual(origin.*, originOf(folder).?);
        try folder.deleteFile(io, "file");
        var buffer: [40]u8 = undefined;
        try std.testing.expectEqual(origin.*, Origin.parse(try std.fmt.bufPrint(&buffer, "{f}", .{origin.*})).?);
        // The same once it has another name.
        try tmp.dir.rename("one", tmp.dir, "moved", io);
        const moved = try tmp.dir.openDir(io, "moved", .{});
        defer moved.close(io);
        try std.testing.expectEqual(origin.*, originOf(moved).?);
        try tmp.dir.deleteDir(io, "moved");
    }
    for ([_][]const u8{ "", "yes", "12", "12-", "-12", "x-1" }) |text| try std.testing.expectEqual(null, Origin.parse(text));
}

test free {
    const gpa = std.testing.allocator;
    const room = (try free(gpa, ".")).?;
    try std.testing.expect(room > 0 and room < 1 << 60);
    try std.testing.expectEqual(null, try free(gpa, "no-such-folder"));
}

test "a file that reaches the limit is too long, as for readFileAlloc" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "file", .data = "text" });
    try std.testing.expectError(error.StreamTooLong, readFile(io, tmp.dir, "file", std.testing.allocator, .limited(4)));
    const text = try readFile(io, tmp.dir, "file", std.testing.allocator, .limited(5));
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("text", text);
}

test "reading a file never loses a cancel" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "file", .data = "text" });
    const Reading = struct {
        started: std.atomic.Value(bool) = .init(false),

        /// Returns whether the cancel came.
        fn run(reading: *@This(), folder: Io.Dir) bool {
            const began: Io.Timestamp = .now(std.testing.io, .awake);
            while (began.untilNow(std.testing.io, .awake).toSeconds() < 5) {
                reading.started.store(true, .release);
                const text = readFile(std.testing.io, folder, "file", std.testing.allocator, .limited(100)) catch |err| return err == error.Canceled;
                std.testing.allocator.free(text);
            }
            return false;
        }
    };
    // It takes as much as `readFileAlloc` does.
    try std.testing.expectError(error.StreamTooLong, readFile(io, tmp.dir, "file", std.testing.allocator, .limited(4)));
    for (0..50) |_| {
        var reading: Reading = .{};
        var running = try io.concurrent(Reading.run, .{ &reading, tmp.dir });
        while (!reading.started.load(.acquire)) try std.Thread.yield();
        try std.testing.expect(running.cancel(io));
    }
}

test moveNew {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const root = try std.fs.path.join(memory.allocator(), &.{ ".zig-cache", "tmp", &tmp.sub_path });
    for ([_][]const u8{ "folder", "empty" }) |name| try tmp.dir.createDir(io, name, .default_dir);
    for ([_][]const u8{ "file", "other" }) |name| try tmp.dir.writeFile(io, .{ .sub_path = name, .data = name });
    for ([_][2][]const u8{ .{ "folder", "empty" }, .{ "file", "other" }, .{ "folder", "file" }, .{ "file", "folder" } }) |names| {
        const from = try std.fs.path.join(memory.allocator(), &.{ root, names[0] });
        const to = try std.fs.path.join(memory.allocator(), &.{ root, names[1] });
        try std.testing.expectError(error.PathAlreadyExists, moveNew(io, from, to));
        const free_name = try std.mem.concat(memory.allocator(), u8, &.{ to, " 2" });
        try moveNew(io, from, free_name);
        try moveNew(io, free_name, from);
    }
}

test "a folder is moved once the program that has a file of it open lets go" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const root = try std.fs.path.join(memory.allocator(), &.{ ".zig-cache", "tmp", &tmp.sub_path });
    const from = try std.fs.path.join(memory.allocator(), &.{ root, "from" });
    const to = try std.fs.path.join(memory.allocator(), &.{ root, "to" });
    try tmp.dir.createDir(io, "from", .default_dir);
    const file = try tmp.dir.createFile(io, "from/open", .{});
    const close = struct {
        fn run(opened: Io.File) void {
            std.testing.io.sleep(.fromMilliseconds(100), .awake) catch {};
            opened.close(std.testing.io);
        }
    };
    var closing = try io.concurrent(close.run, .{file});
    defer closing.await(io);
    try move(io, from, to);
    try tmp.dir.access(io, "to/open", .{});
    try std.testing.expectError(error.FileNotFound, move(io, from, to));
}
