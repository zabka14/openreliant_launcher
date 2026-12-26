//! How much room a disk has, which the standard library doesn't tell.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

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

extern "kernel32" fn GetDiskFreeSpaceExW(folder: [*:0]const u16, available: *u64, total: ?*u64, all_free: ?*u64) callconv(.winapi) c_int;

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

test free {
    const gpa = std.testing.allocator;
    const room = (try free(gpa, ".")).?;
    try std.testing.expect(room > 0 and room < 1 << 60);
    try std.testing.expectEqual(null, try free(gpa, "no-such-folder"));
}
