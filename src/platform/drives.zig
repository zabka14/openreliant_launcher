//! The drives that hold a disc: where the system shows its files. Only the system's own list is asked
//! for, and the root of a disc where the list doesn't tell one disc from another.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const Place = struct {
    /// The folder that shows the disc's files: a full path.
    path: []const u8,
    /// A number that another disc in the same drive doesn't have.
    disc: u64,
    /// Whether the system shows the disc's files. One that Linux hasn't mounted has the drive's device
    /// for its path, such as `/dev/sr0`, and no number.
    mounted: bool = true,
};

const Error = Allocator.Error || Io.Cancelable;

/// The places where a disc is mounted now, in the order the system gives. Images of discs that the
/// system shows as drives count. The system may take a while to answer, for a disc that starts turning.
pub fn list(arena: Allocator, io: Io) Error![]const Place {
    return switch (builtin.os.tag) {
        .windows => windowsDrives(arena, io),
        .macos => volumes(arena, io, "/Volumes"),
        else => mounts(arena, io),
    };
}

/// The CD drives with a disc in them, such as `D:\`.
fn windowsDrives(arena: Allocator, io: Io) Error![]const Place {
    // Windows would show a box about a drive without a disc.
    var mode: u32 = 0;
    const quiet = SetThreadErrorMode(fail_critical_errors, &mode) != 0;
    defer if (quiet) {
        _ = SetThreadErrorMode(mode, null);
    };
    var places: std.ArrayList(Place) = .empty;
    const drives = GetLogicalDrives();
    for (0..26) |index| {
        if (drives & @as(u32, 1) << @intCast(index) == 0) continue;
        try io.checkCancel();
        const letter: u8 = 'A' + @as(u8, @intCast(index));
        const root = [_:0]u16{ letter, ':', '\\' };
        if (GetDriveTypeW(&root) != drive_cdrom) continue;
        var label: [256:0]u16 = @splat(0);
        var serial: u32 = 0;
        // It fails for an empty drive.
        if (GetVolumeInformationW(&root, &label, label.len + 1, &serial, null, null, null, 0) == 0) continue;
        try places.append(arena, .{
            .path = try arena.dupe(u8, &.{ letter, ':', '\\' }),
            .disc = std.hash.Wyhash.hash(serial, std.mem.sliceAsBytes(std.mem.sliceTo(&label, 0))),
        });
    }
    return places.items;
}

const drive_cdrom = 5;
const fail_critical_errors = 1;

extern "kernel32" fn GetLogicalDrives() callconv(.winapi) u32;
extern "kernel32" fn GetDriveTypeW(root: [*:0]const u16) callconv(.winapi) c_uint;
extern "kernel32" fn SetThreadErrorMode(mode: u32, old: ?*u32) callconv(.winapi) c_int;
extern "kernel32" fn GetVolumeInformationW(root: [*:0]const u16, label: ?[*]u16, label_len: u32, serial: ?*u32, longest: ?*u32, flags: ?*u32, system: ?[*]u16, system_len: u32) callconv(.winapi) c_int;

/// The mounted systems that a disc has.
fn mounts(arena: Allocator, io: Io) Error![]const Place {
    const table = readTable(arena, io) catch |err| return switch (err) {
        error.Canceled, error.OutOfMemory => |other| other,
        else => &.{},
    };
    const paths = try discMounts(arena, table);
    var places: std.ArrayList(Place) = .empty;
    for (paths) |path| if (try placeAt(io, path)) |place| try places.append(arena, place);
    if (builtin.os.tag == .linux) for (try unmountedDrives(arena, io, table)) |device| {
        try places.append(arena, .{ .path = device, .disc = 0, .mounted = false });
    };
    return places.items;
}

/// The CD drives of Linux, such as `/dev/sr0`, that hold a disc which `table`, the table of mounts,
/// doesn't show. The player has to open it in their file manager first. A drive the launcher may not
/// open isn't told.
fn unmountedDrives(arena: Allocator, io: Io, table: []const u8) Error![]const [:0]const u8 {
    var devices: std.ArrayList([:0]const u8) = .empty;
    var block = Io.Dir.cwd().openDir(io, "/sys/block", .{ .iterate = true }) catch |err| return if (err == error.Canceled) error.Canceled else devices.items;
    defer block.close(io);
    var entries = block.iterate();
    while (entries.next(io) catch |err| return if (err == error.Canceled) error.Canceled else devices.items) |entry| {
        if (!std.mem.startsWith(u8, entry.name, cd_prefix)) continue;
        const device = try std.fmt.allocPrintSentinel(arena, "/dev/{s}", .{entry.name}, 0);
        if (!try isMounted(arena, io, table, device) and holdsDisc(device)) try devices.append(arena, device);
    }
    return devices.items;
}

/// The names Linux gives its CD drives in `/sys/block`.
const cd_prefix = "sr";

/// Whether `table` mounts `device`, with any file system, maybe through a link such as `/dev/cdrom`.
fn isMounted(arena: Allocator, io: Io, table: []const u8, device: []const u8) Allocator.Error!bool {
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const source = try unescape(arena, words.next() orelse continue);
        if (std.mem.eql(u8, source, device)) return true;
        if (!std.mem.startsWith(u8, source, "/dev/")) continue;
        const real = Io.Dir.cwd().realPathFileAlloc(io, source, arena) catch continue;
        if (std.mem.eql(u8, real, device)) return true;
    }
    return false;
}

/// Whether the drive at `device` holds a disc that it has read, as the drive itself says.
fn holdsDisc(device: [:0]const u8) bool {
    const linux = std.os.linux;
    // Without waiting for a disc, and without closing the tray of a drive that is open.
    const opened = linux.open(device, .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0);
    if (linux.errno(opened) != .SUCCESS) return false;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    const status = linux.ioctl(fd, cdrom_drive_status, cdsl_current);
    return linux.errno(status) == .SUCCESS and status == cds_disc_ok;
}

// From Linux's `cdrom.h`.
const cdrom_drive_status = 0x5326;
const cdsl_current = std.math.maxInt(c_int);
const cds_disc_ok = 4;

fn readTable(arena: Allocator, io: Io) ![]const u8 {
    const file = try Io.Dir.cwd().openFile(io, "/proc/self/mounts", .{});
    defer file.close(io);
    // The system gives the file a size of 0, at which any other way of reading stops.
    var reader = file.readerStreaming(io, &.{});
    return reader.interface.allocRemaining(arena, .unlimited) catch |err| switch (err) {
        error.ReadFailed => reader.err.?,
        else => |other| other,
    };
}

test readTable {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const table = try readTable(memory.allocator(), std.testing.io);
    try std.testing.expect(std.mem.find(u8, table, " / ") != null);
}

/// The mount points of the discs in `table`, which is what Linux writes in `/proc/self/mounts`.
fn discMounts(arena: Allocator, table: []const u8) Allocator.Error![]const []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        _ = words.next();
        const path = words.next() orelse continue;
        const system = words.next() orelse continue;
        if (!std.mem.eql(u8, system, "iso9660") and !std.mem.eql(u8, system, "udf")) continue;
        try paths.append(arena, try unescape(arena, path));
    }
    return paths.items;
}

/// Linux writes the spaces, tabs, line ends and backslashes of a path as a backslash and the
/// character's number, in three octal digits.
fn unescape(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var path: std.ArrayList(u8) = .empty;
    var rest = text;
    while (rest.len > 0) {
        if (rest[0] == '\\' and rest.len >= 4) if (std.fmt.parseInt(u8, rest[1..4], 8)) |character| {
            try path.append(arena, character);
            rest = rest[4..];
            continue;
        } else |_| {};
        try path.append(arena, rest[0]);
        rest = rest[1..];
    }
    return path.items;
}

/// The volumes that macOS shows in the folder `path`: the discs are among them, as folders. The link is
/// the startup disk.
fn volumes(arena: Allocator, io: Io, path: []const u8) Error![]const Place {
    var places: std.ArrayList(Place) = .empty;
    var folder = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| return if (err == error.Canceled) error.Canceled else &.{};
    defer folder.close(io);
    var entries = folder.iterate();
    while (entries.next(io) catch |err| return if (err == error.Canceled) error.Canceled else places.items) |entry| {
        if (entry.kind != .directory) continue;
        const volume = try std.fs.path.join(arena, &.{ path, entry.name });
        if (try placeAt(io, volume)) |place| try places.append(arena, place);
    }
    return places.items;
}

/// The disc shown at `path`, told from others by the date of its root and the names there: neither is
/// enough alone, since the discs of a set can have the same date. Null when it has just gone.
fn placeAt(io: Io, path: []const u8) Io.Cancelable!?Place {
    const disc = hashRoot(io, path) catch |err| return if (err == error.Canceled) error.Canceled else null;
    return .{ .path = path, .disc = disc };
}

fn hashRoot(io: Io, path: []const u8) !u64 {
    var root = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer root.close(io);
    var hash: std.hash.Wyhash = .init(0);
    const stat = try root.stat(io);
    hash.update(std.mem.asBytes(&stat.mtime.nanoseconds));
    var entries = root.iterate();
    while (try entries.next(io)) |entry| {
        hash.update(entry.name);
        hash.update("/");
    }
    return hash.final();
}

test discMounts {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    // The first disc was recorded on Ubuntu, for an image made by hand. The others follow its form.
    const table =
        \\/dev/sdd / ext4 rw,relatime,discard,errors=remount-ro,data=ordered 0 0
        \\proc /proc proc rw,nosuid,nodev,noexec,noatime 0 0
        \\/dev/loop0 /tmp/t9/My\040old\040disc iso9660 ro,relatime,nojoliet,check=s,map=n,blocksize=2048,iocharset=utf8 0 0
        \\/dev/sr1 /media/player/a\134b udf ro,relatime,iocharset=utf8 0 0
        \\/dev/sdb1 /media/player/iso9660 vfat rw,relatime 0 0
        \\cut short
        \\
    ;
    const paths = try discMounts(memory.allocator(), table);
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{ "/tmp/t9/My old disc", "/media/player/a\\b" }), paths);
}

test isMounted {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const table =
        \\/dev/sdd / ext4 rw 0 0
        \\/dev/sr0 /media/player/My\040disc hfsplus ro 0 0
        \\
    ;
    try std.testing.expect(try isMounted(arena, std.testing.io, table, "/dev/sr0"));
    try std.testing.expect(!try isMounted(arena, std.testing.io, table, "/dev/sr1"));
}

test volumes {
    const io = std.testing.io;
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    try tmp.dir.createDirPath(io, "A disc");
    try tmp.dir.writeFile(io, .{ .sub_path = "file", .data = "" });
    const places = try volumes(arena, io, root);
    try std.testing.expectEqual(1, places.len);
    try std.testing.expectEqualStrings("A disc", std.fs.path.basename(places[0].path));
    // It stays the same disc.
    try std.testing.expectEqual(places[0].disc, (try volumes(arena, io, root))[0].disc);
    // One with other files isn't, even from the same day.
    var disc = try tmp.dir.openDir(io, "A disc", .{});
    defer disc.close(io);
    const day = (try disc.stat(io)).mtime;
    try disc.writeFile(io, .{ .sub_path = "another", .data = "" });
    // The standard library can't set a date on Windows, where the folder has a new one.
    if (builtin.os.tag != .windows) try tmp.dir.setTimestamps(io, "A disc", .{ .modify_timestamp = .{ .new = day } });
    try std.testing.expect(places[0].disc != (try volumes(arena, io, root))[0].disc);
    try std.testing.expectEqual(0, (try volumes(arena, io, "/no/such/folder")).len);
}

test "the system's list can be read" {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    for (try list(memory.allocator(), std.testing.io)) |place| try std.testing.expect(std.fs.path.isAbsolute(place.path));
}
