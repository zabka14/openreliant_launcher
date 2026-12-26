//! A game, an engine and a program that don't exist, for the tests of what works on any of them.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const contract = @import("game.zig");
const Game = contract.Game;
const Engine = @import("engines.zig").Engine;

/// Copies of the program in `stand_in_program.zig`, each in a temporary folder of its own with the
/// replies the test gives it.
pub const Program = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    /// The program's folder, and the program: full paths.
    folder: []const u8,
    path: []const u8,

    /// A copy named `name`, with the system's extension for a program.
    pub fn create(name: []const u8) !Program {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        const file = try std.mem.concat(memory.allocator(), u8, &.{ name, builtin.target.exeFileExt() });
        try Io.Dir.cwd().copyFile(@import("stand_in_program").path, tmp.dir, file, testing.io, .{});
        const path = try std.fs.path.join(memory.allocator(), &.{ folder, file });
        return .{ .memory = memory, .tmp = tmp, .folder = folder, .path = path };
    }

    pub fn destroy(program: *Program) void {
        program.tmp.cleanup();
        program.memory.deinit();
    }

    /// Memory that lives as long as the program.
    pub fn arena(program: *Program) Allocator {
        return program.memory.allocator();
    }

    pub const Reply = struct { stdout: []const u8 = "", stderr: []const u8 = "", exit: u8 = 0 };

    /// What it does from now on when asked for `name`: `version`, `install` or `play`.
    pub fn reply(program: *Program, name: []const u8, what: Reply) !void {
        const exit = try std.fmt.allocPrint(program.arena(), "{d}", .{what.exit});
        for ([_]struct { []const u8, []const u8 }{ .{ "stdout", what.stdout }, .{ "stderr", what.stderr }, .{ "exit", exit } }) |part| {
            const file = try std.fmt.allocPrint(program.arena(), "{s}.{s}.txt", .{ name, part[0] });
            try program.tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = part[1] });
        }
    }

    /// Makes it stay once it has written its reply, until `release`.
    pub fn hold(program: *Program) !void {
        try program.tmp.dir.writeFile(testing.io, .{ .sub_path = "hold", .data = "" });
    }

    pub fn release(program: *Program) !void {
        try program.tmp.dir.deleteFile(testing.io, "hold");
    }

    /// The arguments it was last given, one on each line, once it has started.
    pub fn arguments(program: *Program) ![]const u8 {
        try program.waitFor("arguments.txt");
        return program.tmp.dir.readFileAlloc(testing.io, "arguments.txt", program.arena(), .unlimited);
    }

    /// Waits for it to end by itself.
    pub fn waitEnd(program: *Program) !void {
        try program.waitFor("ended.txt");
    }

    fn waitFor(program: *Program, file: []const u8) !void {
        for (0..2000) |_| {
            if (program.tmp.dir.access(testing.io, file, .{})) |_| return else |_| {}
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }
};

/// Takes away the right to add files to the folder `path`, or gives it back. False when the user
/// writes everywhere anyway, as root does.
pub fn setWritable(io: Io, path: []const u8, writable: bool) !bool {
    if (builtin.os.tag == .windows) {
        // S-1-1-0 is everyone, in any language.
        const change: []const []const u8 = if (writable) &.{ "/remove:d", "*S-1-1-0" } else &.{ "/deny", "*S-1-1-0:(WD,AD)" };
        const result = try std.process.run(testing.allocator, io, .{ .argv = &.{ "icacls", path, change[0], change[1] } });
        testing.allocator.free(result.stdout);
        testing.allocator.free(result.stderr);
        if (!result.term.success()) return error.TestUnexpectedResult;
        return true;
    }
    try Io.Dir.cwd().setFilePermissions(io, path, .fromMode(if (writable) 0o755 else 0o555), .{});
    return writable or std.c.geteuid() != 0;
}

/// Makes `link` lead to the folder `target`, both full paths. On Windows it is a junction, which every
/// user can make.
pub fn linkFolder(io: Io, target: []const u8, link: []const u8) !void {
    if (builtin.os.tag != .windows) return Io.Dir.cwd().symLink(io, target, link, .{ .is_directory = true });
    // It takes a forward slash for an option.
    const from = try std.fs.path.resolve(testing.allocator, &.{link});
    defer testing.allocator.free(from);
    const to = try std.fs.path.resolve(testing.allocator, &.{target});
    defer testing.allocator.free(to);
    const result = try std.process.run(testing.allocator, io, .{ .argv = &.{ "cmd", "/c", "mklink", "/J", from, to } });
    testing.allocator.free(result.stdout);
    testing.allocator.free(result.stderr);
    if (!result.term.success()) return error.TestUnexpectedResult;
}

/// Opens the file `path` so that Windows lets nobody delete it until it is closed, as the programs of
/// others do. The standard library always lets others delete, hence the call to the system.
pub fn holdFile(path: []const u8) !Io.File {
    const generic_read = 0x8000_0000;
    const share_read = 1;
    const open_existing = 3;
    const wide = try std.unicode.wtf8ToWtf16LeAllocZ(testing.allocator, path);
    defer testing.allocator.free(wide);
    const handle = CreateFileW(wide, generic_read, share_read, null, open_existing, 0, null);
    if (handle == std.os.windows.INVALID_HANDLE_VALUE) return error.TestUnexpectedResult;
    return .{ .handle = handle, .flags = .{ .nonblocking = false } };
}

extern "kernel32" fn CreateFileW(path: [*:0]const u16, access: u32, share: u32, security: ?*anyopaque, creation: u32, flags: u32, template: ?std.os.windows.HANDLE) callconv(.winapi) std.os.windows.HANDLE;

pub const engine: Engine = .{
    .id = "stand-in-engine",
    .name = "Stand-in Engine",
    .program = "engine",
    .repository = "stand-in/engine",
    .minimum = std.SemanticVersion.parse("1.1.0-rc.3") catch unreachable,
    .log = "engine.log",
    .report = "https://example.com/report",
};

/// A game made of one file, `game.dat`.
pub const game: Game = .{
    .id = "stand-in",
    .name = "Stand-in Game",
    .engine = &engine,
    .inspect = inspect,
    .arguments = arguments,
};

fn inspect(arena: Allocator, io: Io, path: []const u8) contract.InspectError!contract.Inspection {
    const file = try std.fs.path.join(arena, &.{ path, "game.dat" });
    Io.Dir.cwd().access(io, file, .{}) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        error.FileNotFound => if (Io.Dir.cwd().access(io, path, .{})) |_| .{ .missing = "game.dat" } else |_| .no_folder,
        else => .{ .unreadable = err },
    };
    return .{ .installed = try arena.dupe(u8, path) };
}

fn arguments(arena: Allocator, folder: []const u8) Allocator.Error![]const []const u8 {
    return arena.dupe([]const u8, &.{ "--play", folder });
}

test game {
    try testing.expect(contract.isId(game.id));
}
