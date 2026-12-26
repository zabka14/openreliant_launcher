//! A program that stands in for the engine in the tests. It plays the replies a test puts beside it
//! (`stand_in.Program`), and never runs in the launcher.
//!
//! Its first argument picks the reply: `version` for `--version`, `install` for `install`, or
//! `translate` when that comes with `--translation`, and `play` for anything else. From its own folder
//! it then:
//!
//! - writes the arguments it was given to `arguments.txt` and `<reply>.arguments.txt`, one on each line;
//! - copies the files of the folder `<reply>.files`, where there is one, into the folder its last
//!   argument names;
//! - adds them to `installs.txt` when it is asked to install;
//! - copies `<reply>.stdout.txt` and `<reply>.stderr.txt`, where they exist, to its outputs;
//! - starts itself again where there is a file named `starts`: that one writes `another.txt`, waits in
//!   the same way, and writes `another-ended.txt`;
//! - waits for as long as there is a file named `hold`;
//! - writes `ended.txt`, and exits with the code in `<reply>.exit.txt`, or 0.

const std = @import("std");
const Io = std.Io;

/// How long it waits on `hold` at most, so that a test that fails leaves nothing running.
const longest_hold: Io.Duration = .fromSeconds(20);

/// The argument it starts itself with.
const another = "--another";

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var folder = try Io.Dir.openDirAbsolute(io, try std.process.executableDirPathAlloc(io, arena), .{});
    defer folder.close(io);

    const first: []const u8 = if (args.len > 1) args[1] else "";
    if (std.mem.eql(u8, first, another)) {
        try folder.writeFile(io, .{ .sub_path = "another.txt", .data = "" });
        try waitRelease(io, folder);
        try folder.writeFile(io, .{ .sub_path = "another-ended.txt", .data = "" });
        return 0;
    }

    var given: std.ArrayList(u8) = .empty;
    for (args[1..]) |arg| try given.print(arena, "{s}\n", .{arg});
    const translates = for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--translation")) break true;
    } else false;
    const reply = if (std.mem.eql(u8, first, "--version")) "version" else if (!std.mem.eql(u8, first, "install")) "play" else if (translates) "translate" else "install";
    try folder.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}.arguments.txt", .{reply}), .data = given.items });
    if (folder.openDir(io, try std.fmt.allocPrint(arena, "{s}.files", .{reply}), .{ .iterate = true })) |files| {
        var target = try Io.Dir.cwd().openDir(io, args[args.len - 1], .{});
        defer target.close(io);
        var entries = files.iterate();
        while (try entries.next(io)) |entry| try files.copyFile(entry.name, target, entry.name, io, .{});
    } else |_| {}
    // Written whole under another name first: a test waits for the file, then reads it. Each run has its
    // own name, since the launcher may ask for the version while the game starts.
    var number: u64 = undefined;
    io.random(std.mem.asBytes(&number));
    const part = try std.fmt.allocPrint(arena, "arguments-{x}.part", .{number});
    try folder.writeFile(io, .{ .sub_path = part, .data = given.items });
    try folder.rename(part, folder, "arguments.txt", io);

    if (std.mem.eql(u8, first, "install")) {
        const before = try read(io, arena, folder, "installs.txt") orelse "";
        try folder.writeFile(io, .{ .sub_path = "installs.txt", .data = try std.mem.concat(arena, u8, &.{ before, given.items }) });
    }

    for ([_]struct { []const u8, Io.File }{ .{ "stdout", .stdout() }, .{ "stderr", .stderr() } }) |output| {
        const name, const file = output;
        const text = try read(io, arena, folder, try std.fmt.allocPrint(arena, "{s}.{s}.txt", .{ reply, name })) orelse continue;
        try file.writeStreamingAll(io, text);
    }

    if (folder.access(io, "starts", .{})) |_| {
        const program = try std.process.executablePathAlloc(io, arena);
        _ = try std.process.spawn(io, .{ .argv = &.{ program, another }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .create_no_window = true });
    } else |_| {}
    try waitRelease(io, folder);
    try folder.writeFile(io, .{ .sub_path = "ended.txt", .data = "" });
    const code = try read(io, arena, folder, try std.fmt.allocPrint(arena, "{s}.exit.txt", .{reply})) orelse return 0;
    return std.fmt.parseInt(u8, code, 10);
}

fn waitRelease(io: Io, folder: Io.Dir) !void {
    const started: Io.Timestamp = .now(io, .awake);
    while (started.untilNow(io, .awake).nanoseconds < longest_hold.nanoseconds) {
        folder.access(io, "hold", .{}) catch return;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
}

fn read(io: Io, arena: std.mem.Allocator, folder: Io.Dir, name: []const u8) !?[]const u8 {
    return folder.readFileAlloc(io, name, arena, .unlimited) catch |err| switch (err) {
        error.FileNotFound => null,
        else => err,
    };
}
