//! The files the launcher keeps of what went on, in its folder of logs: one for each time, named
//! after what it is about and when, the last few of each.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

/// How many files of a kind are kept. The oldest goes when there is one more.
pub const most = 10;

const extension = ".txt";

pub const Made = struct {
    file: Io.File,
    path: []const u8,

    /// Removes a file that couldn't be written.
    pub fn discard(made: Made, io: Io) void {
        made.file.close(io);
        Io.Dir.cwd().deleteFile(io, made.path) catch {};
    }
};

/// Makes the file for what happened at `time`, in the folder at `folder`, which is made if it isn't
/// there. Its name is `kind`, a hyphen and the time. What it returns is in `arena`.
pub fn create(arena: Allocator, io: Io, folder: []const u8, kind: []const u8, time: Io.Timestamp) !Made {
    var opened = try Io.Dir.cwd().createDirPathOpen(io, folder, .{ .open_options = .{ .iterate = true } });
    defer opened.close(io);
    try removeOldest(arena, io, opened, kind);
    // Two in the same second get different names, a second apart.
    var moment = time;
    while (true) : (moment = moment.addDuration(.fromSeconds(1))) {
        const name = try Moment.of(moment).fileName(arena, kind);
        const file = opened.createFile(io, name, .{ .exclusive = true }) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => |other| return other,
        };
        errdefer file.close(io);
        return .{ .file = file, .path = try std.fs.path.join(arena, &.{ folder, name }) };
    }
}

/// Makes room for one more file. Their names are in the order of their times.
fn removeOldest(arena: Allocator, io: Io, folder: Io.Dir, kind: []const u8) !void {
    var names: std.ArrayList([]const u8) = .empty;
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind == .file and isKept(entry.name, kind)) try names.append(arena, try arena.dupe(u8, entry.name));
    }
    if (names.items.len < most) return;
    std.mem.sort([]const u8, names.items, {}, isBefore);
    for (names.items[0 .. names.items.len - most + 1]) |name| folder.deleteFile(io, name) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        // It may be open in another program, and goes the next time.
        else => {},
    };
}

fn isBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Whether `name` is one that `Moment.fileName` makes. Other files of the folder are left alone.
fn isKept(name: []const u8, kind: []const u8) bool {
    if (!std.mem.startsWith(u8, name, kind)) return false;
    const shape = "-0000-00-00-000000" ++ extension;
    const rest = name[kind.len..];
    if (rest.len != shape.len) return false;
    for (rest, shape) |character, expected| {
        if (if (expected == '0') !std.ascii.isDigit(character) else character != expected) return false;
    }
    return true;
}

/// A time of the system's clock, in UTC.
pub const Moment = struct {
    year: u16,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,

    pub fn of(timestamp: Io.Timestamp) Moment {
        const seconds: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(0, timestamp.toSeconds())) };
        const day = seconds.getEpochDay().calculateYearDay();
        const month = day.calculateMonthDay();
        const time = seconds.getDaySeconds();
        return .{
            .year = day.year,
            .month = month.month.numeric(),
            .day = month.day_index + 1,
            .hour = time.getHoursIntoDay(),
            .minute = time.getMinutesIntoHour(),
            .second = time.getSecondsIntoMinute(),
        };
    }

    pub fn words(moment: Moment, arena: Allocator) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2} UTC", .{ moment.year, moment.month, moment.day, moment.hour, moment.minute, moment.second });
    }

    fn fileName(moment: Moment, arena: Allocator, kind: []const u8) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "{s}-{d:0>4}-{d:0>2}-{d:0>2}-{d:0>2}{d:0>2}{d:0>2}" ++ extension, .{ kind, moment.year, moment.month, moment.day, moment.hour, moment.minute, moment.second });
    }
};

test "each kind keeps its own last files" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const folder = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    // 2026-12-26 14:52:10 UTC.
    const time: Io.Timestamp = .{ .nanoseconds = 1798296730 * std.time.ns_per_s };
    for (0..most + 1) |_| (try create(arena, testing.io, folder, "crash", time)).file.close(testing.io);
    const other = try create(arena, testing.io, folder, "install", time);
    other.file.close(testing.io);
    try testing.expectEqualStrings("install-2026-12-26-145210.txt", std.fs.path.basename(other.path));
    var count: usize = 0;
    var entries = tmp.dir.iterate();
    while (try entries.next(testing.io)) |_| count += 1;
    try testing.expectEqual(most + 1, count);
}
