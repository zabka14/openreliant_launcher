//! Files that a running program holds, which tell the launcher that it still runs: another launcher
//! on the same data folder, or a game started before the launcher was closed.
//!
//! The system lets go of the file when the last program that has it open ends, however it ends. So
//! nothing is left behind by a crash, and a program that got the same process id later isn't
//! mistaken for the one that ended. A program that the launcher starts holds the file too when it is
//! given it (`process.Outputs.held`), and goes on holding it once the launcher has closed.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const windows = std.os.windows;

const process = @import("process.zig");
const stand_in = @import("stand_in.zig");

pub const Error = Io.File.OpenError || error{Held};

/// Opens the file `name` of `folder` and holds it until it is closed here and in every program that
/// was given it. The file is made if it isn't there, and stays there after. `error.Held` when a
/// program holds it already.
pub fn take(io: Io, folder: Io.Dir, name: []const u8) Error!Io.File {
    if (builtin.os.tag == .windows) return takeWindows(folder, name);
    // The lock belongs to the open file, which a program started with it shares.
    return folder.createFile(io, name, .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true }) catch |err| switch (err) {
        error.WouldBlock => error.Held,
        else => |other| other,
    };
}

/// Whether a program holds the file `name` of `folder`. False when that can't be told.
pub fn isHeld(io: Io, folder: Io.Dir, name: []const u8) bool {
    folder.access(io, name, .{}) catch return false;
    const file = take(io, folder, name) catch |err| return err == error.Held;
    file.close(io);
    return false;
}

/// On Windows a lock on a file belongs to the program that took it, and goes when that one ends. But
/// a file opened for writing without letting others write can't be opened for writing again, until
/// each program that was given it has ended. Programs that only read it, such as a virus scanner,
/// don't matter. The standard library always lets others write, hence the call to the system.
fn takeWindows(folder: Io.Dir, name: []const u8) Error!Io.File {
    var buffer: [64]u16 = undefined;
    const length = std.unicode.wtf8ToWtf16Le(&buffer, name) catch return error.BadPathName;
    var handle: windows.HANDLE = undefined;
    var status_block: windows.IO_STATUS_BLOCK = undefined;
    return switch (windows.ntdll.NtCreateFile(
        &handle,
        .{ .STANDARD = .{ .SYNCHRONIZE = true }, .GENERIC = .{ .WRITE = true } },
        &.{ .RootDirectory = folder.handle, .ObjectName = @constCast(&windows.UNICODE_STRING.init(buffer[0..length])) },
        &status_block,
        null,
        .{ .NORMAL = true },
        .{ .READ = true, .DELETE = true },
        .OPEN_IF,
        .{ .NON_DIRECTORY_FILE = true, .IO = .SYNCHRONOUS_NONALERT },
        null,
        0,
    )) {
        .SUCCESS => .{ .handle = handle, .flags = .{ .nonblocking = false } },
        .SHARING_VIOLATION => error.Held,
        .ACCESS_DENIED => error.AccessDenied,
        .FILE_IS_A_DIRECTORY => error.IsDir,
        .DISK_FULL => error.NoSpaceLeft,
        else => |status| windows.unexpectedStatus(status),
    };
}

const testing = std.testing;

test "a file is held by one program at a time, until it is closed" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try testing.expect(!isHeld(io, tmp.dir, "held"));
    // Asking doesn't make it.
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "held", .{}));
    const file = try take(io, tmp.dir, "held");
    try testing.expect(isHeld(io, tmp.dir, "held"));
    try testing.expectError(error.Held, take(io, tmp.dir, "held"));
    file.close(io);
    try testing.expect(!isHeld(io, tmp.dir, "held"));
    // The one that is still there from the last time is taken again.
    (try take(io, tmp.dir, "held")).close(io);
}

test "a program holds the file it was given until it ends, and one it wasn't given doesn't" {
    const io = testing.io;
    var program: stand_in.Program = try .create("engine");
    defer program.destroy();
    try program.hold();
    const file = try take(io, program.tmp.dir, "given");
    const own = try take(io, program.tmp.dir, "own");
    var child = try process.start(io, &.{program.path}, .{ .held = &.{file} });
    // The launcher closes: what it had open goes.
    file.close(io);
    own.close(io);
    _ = try program.arguments();
    try testing.expect(isHeld(io, program.tmp.dir, "given"));
    try testing.expect(!isHeld(io, program.tmp.dir, "own"));
    try program.release();
    _ = try child.wait(io);
    try testing.expect(!isHeld(io, program.tmp.dir, "given"));

    // Stopped by force, as a crash would.
    try program.tmp.dir.deleteFile(io, "arguments.txt");
    try program.hold();
    const again = try take(io, program.tmp.dir, "given");
    child = try process.start(io, &.{program.path}, .{ .held = &.{again} });
    again.close(io);
    _ = try program.arguments();
    try testing.expect(isHeld(io, program.tmp.dir, "given"));
    child.kill(io);
    try testing.expect(!isHeld(io, program.tmp.dir, "given"));
}
