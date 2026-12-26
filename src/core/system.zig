//! The version of the system that the launcher runs on, for what needs a recent one.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

/// A system that something needs, in this version or a later one.
pub const Needed = struct {
    os: std.Target.Os.Tag,
    major: u32,
    /// As the player reads it, such as "Windows 10".
    name: []const u8,
};

/// The first number of the system's version, such as 10 for Windows 10 and 11. Null when the system doesn't
/// tell, and on Linux, whose version says little of what it can run.
pub fn major() ?u32 {
    switch (builtin.os.tag) {
        .windows => {
            const windows = std.os.windows;
            var version: windows.RTL_OSVERSIONINFOW = undefined;
            version.dwOSVersionInfoSize = @sizeOf(@TypeOf(version));
            return if (windows.ntdll.RtlGetVersion(&version) == .SUCCESS) version.dwMajorVersion else null;
        },
        .macos => {
            var text: [32]u8 = undefined;
            var length: usize = text.len;
            if (std.c.sysctlbyname("kern.osproductversion", &text, &length, null, 0) != 0) return null;
            return firstNumber(std.mem.sliceTo(text[0..length], 0));
        },
        else => return null,
    }
}

fn firstNumber(version: []const u8) ?u32 {
    return std.fmt.parseInt(u32, std.mem.sliceTo(version, '.'), 10) catch null;
}

test firstNumber {
    try testing.expectEqual(15, firstNumber("15.6.1"));
    try testing.expectEqual(26, firstNumber("26"));
    try testing.expectEqual(null, firstNumber(""));
}

test major {
    // The launcher itself needs Windows 10.
    if (builtin.os.tag == .windows) try testing.expect(major().? >= 10);
    if (builtin.os.tag == .linux) try testing.expectEqual(null, major());
}
