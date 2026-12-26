//! What is kept when the game stops with an error: one file with how it ended, the end of what the
//! engine wrote to its standard error, and the engine's own log. The engine starts its log afresh at
//! each run, and the reason why it stopped is often in its standard error alone.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Term = std.process.Child.Term;

const strings = @import("strings.zig");

/// How many files are kept. The oldest goes when there is one more.
pub const most_kept = 10;

/// How much of the engine's log is kept: its end, when it is longer.
const longest_log = 8 * 1024 * 1024;

/// The longest reason shown to the player.
const longest_reason = 200;

/// A file system may round a file's time down, by up to this on the ones that round the most.
const time_slack: Io.Duration = .fromSeconds(2);

pub const Source = struct {
    /// The folder the files go in.
    folder: []const u8,
    /// The engine's own log.
    log: []const u8,
    /// The game's name, and the engine's with its version.
    game: []const u8,
    engine: []const u8,
};

pub const End = struct {
    started: Io.Timestamp,
    ended: Io.Timestamp,
    term: Term,
    /// What the engine wrote last to its standard error.
    errors: []const u8,
};

/// Writes the file, and returns its path, in `arena`. When it can't be written, returns the path of
/// the engine's own log, or null when the engine wrote none during the run.
pub fn keep(arena: Allocator, io: Io, source: Source, end: End) (Io.Cancelable || Allocator.Error)!?[]const u8 {
    const log = readLog(arena, io, source.log, end.started) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |other| return other,
        else => null,
    };
    return write(arena, io, source, end, log) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |other| other,
        else => if (log != null) source.log else null,
    };
}

/// The log at `path`, or null when it is older than the run: the engine plays from a folder it can't
/// write in, and a log from another day would mislead.
fn readLog(arena: Allocator, io: Io, path: []const u8, started: Io.Timestamp) !?[]const u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.mtime.addDuration(time_slack).nanoseconds < started.nanoseconds) return null;
    return try readEnd(arena, io, file, longest_log);
}

/// The last `longest` bytes of `file`, or all of it.
pub fn readEnd(arena: Allocator, io: Io, file: Io.File, longest: usize) ![]const u8 {
    const length = try file.length(io);
    const buffer = try arena.alloc(u8, @intCast(@min(length, longest)));
    return buffer[0..try file.readPositionalAll(io, buffer, length - buffer.len)];
}

const prefix = "crash-";
const extension = ".txt";

fn write(arena: Allocator, io: Io, source: Source, end: End, log: ?[]const u8) ![]const u8 {
    var folder = try Io.Dir.cwd().createDirPathOpen(io, source.folder, .{ .open_options = .{ .iterate = true } });
    defer folder.close(io);
    try removeOldest(arena, io, folder);

    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, try strings.fill(arena, strings.crash.heading, .{
        .game = source.game,
        .engine = source.engine,
        .system = @tagName(builtin.os.tag) ++ " " ++ @tagName(builtin.cpu.arch),
        .started = try Moment.of(end.started).words(arena),
        .ended = try Moment.of(end.ended).words(arena),
        .how = try how(arena, end.term),
    }));
    if (end.errors.len > 0) try text.appendSlice(arena, try part(arena, strings.crash.errors, end.errors));
    if (log) |lines| try text.appendSlice(arena, try part(arena, std.fs.path.basename(source.log), lines));

    // Two in the same second get different names, a second apart.
    var moment = end.ended;
    const name, const file = while (true) : (moment = moment.addDuration(.fromSeconds(1))) {
        const name = try Moment.of(moment).fileName(arena);
        break .{ name, folder.createFile(io, name, .{ .exclusive = true }) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => |other| return other,
        } };
    };
    errdefer folder.deleteFile(io, name) catch {};
    defer file.close(io);
    try file.writeStreamingAll(io, text.items);
    return std.fs.path.join(arena, &.{ source.folder, name });
}

fn part(arena: Allocator, name: []const u8, lines: []const u8) Allocator.Error![]const u8 {
    const heading = try strings.fill(arena, strings.crash.part, .{ .name = name });
    return std.mem.concat(arena, u8, &.{ heading, lines, if (std.mem.endsWith(u8, lines, "\n")) "" else "\n" });
}

fn how(arena: Allocator, term: Term) Allocator.Error![]const u8 {
    // Zig gives the last 8 bits of the code on Windows, where a crash has a longer one.
    const code = if (builtin.os.tag == .windows) strings.crash.code_end else strings.crash.code;
    return switch (term) {
        .exited => |number| strings.fill(arena, code, .{ .code = try std.fmt.allocPrint(arena, "{d}", .{number}) }),
        .signal, .stopped => |signal| strings.fill(arena, strings.crash.signal, .{ .signal = try std.fmt.allocPrint(arena, "{d}", .{@backingInt(signal)}) }),
        .unknown => strings.crash.unknown,
    };
}

/// Makes room for one more file. Their names are in the order of their times.
fn removeOldest(arena: Allocator, io: Io, folder: Io.Dir) !void {
    var names: std.ArrayList([]const u8) = .empty;
    var entries = folder.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind == .file and isKept(entry.name)) try names.append(arena, try arena.dupe(u8, entry.name));
    }
    if (names.items.len < most_kept) return;
    std.mem.sort([]const u8, names.items, {}, isBefore);
    for (names.items[0 .. names.items.len - most_kept + 1]) |name| folder.deleteFile(io, name) catch |err| switch (err) {
        error.Canceled => |canceled| return canceled,
        // It may be open in another program, and goes the next time.
        else => {},
    };
}

fn isBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Whether `name` is one that `Moment.fileName` makes. Other files of the folder are left alone.
fn isKept(name: []const u8) bool {
    const shape = prefix ++ "0000-00-00-000000" ++ extension;
    if (name.len != shape.len) return false;
    for (name, shape) |character, expected| {
        if (if (expected == '0') !std.ascii.isDigit(character) else character != expected) return false;
    }
    return true;
}

/// A time of the system's clock, in UTC.
const Moment = struct {
    year: u16,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,

    fn of(timestamp: Io.Timestamp) Moment {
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

    fn words(moment: Moment, arena: Allocator) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2} UTC", .{ moment.year, moment.month, moment.day, moment.hour, moment.minute, moment.second });
    }

    fn fileName(moment: Moment, arena: Allocator) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, prefix ++ "{d:0>4}-{d:0>2}-{d:0>2}-{d:0>2}{d:0>2}{d:0>2}" ++ extension, .{ moment.year, moment.month, moment.day, moment.hour, moment.minute, moment.second });
    }
};

/// The line of `errors` that says why the engine `program` stopped, without its beginning, or null
/// when no line does. The last such line is the one: what comes after it, such as a trace, doesn't
/// say why.
pub fn reason(errors: []const u8, program: []const u8) ?[]const u8 {
    var lines = std.mem.splitBackwardsScalar(u8, errors, '\n');
    while (lines.next()) |line| {
        const start, const rest = std.mem.cut(u8, line, ": ") orelse continue;
        for ([_][]const u8{ "error", "panic", program }) |name| if (std.mem.eql(u8, start, name)) {
            const why = std.mem.trim(u8, rest, " \r");
            if (why.len > 0) return why[0..@min(why.len, longest_reason)];
        };
    }
    return null;
}

const testing = std.testing;

/// 2026-12-26 14:52:10 UTC.
const test_time: Io.Timestamp = .{ .nanoseconds = 1798296730 * std.time.ns_per_s };

const Fixture = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,

    fn init() Fixture {
        return .{ .memory = .init(testing.allocator), .tmp = testing.tmpDir(.{ .iterate = true }) };
    }

    fn deinit(fixture: *Fixture) void {
        fixture.tmp.cleanup();
        fixture.memory.deinit();
    }

    fn source(fixture: *Fixture) !Source {
        const arena = fixture.memory.allocator();
        const root = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &fixture.tmp.sub_path });
        return .{
            .folder = try std.fs.path.join(arena, &.{ root, "logs" }),
            .log = try std.fs.path.join(arena, &.{ root, "engine.log" }),
            .game = "Stand-in Game",
            .engine = "Stand-in Engine 1.1.0",
        };
    }

    fn keepOne(fixture: *Fixture, end: End) !?[]const u8 {
        return keep(fixture.memory.allocator(), testing.io, try fixture.source(), end);
    }

    fn read(fixture: *Fixture, path: []const u8) ![]const u8 {
        return Io.Dir.cwd().readFileAlloc(testing.io, path, fixture.memory.allocator(), .unlimited);
    }
};

const test_end: End = .{ .started = test_time, .ended = test_time, .term = .{ .exited = 1 }, .errors = "info: hello\nerror: Broken\n" };

test "how the game ended, its messages and its log are kept in one file" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "engine.log", .data = "info: hello" });
    const path = (try fixture.keepOne(test_end)).?;
    try testing.expectEqualStrings("crash-2026-12-26-145210.txt", std.fs.path.basename(path));
    const text = try fixture.read(path);
    try testing.expect(std.mem.startsWith(u8, text, "Stand-in Game stopped with an error.\n"));
    try testing.expect(std.mem.find(u8, text, "Stand-in Engine 1.1.0\n") != null);
    try testing.expect(std.mem.find(u8, text, "2026-12-26 14:52:10 UTC\n") != null);
    try testing.expect(std.mem.find(u8, text, " 1\n") != null);
    try testing.expect(std.mem.endsWith(u8, text, "info: hello\nerror: Broken\n\n==== engine.log ====\n\ninfo: hello\n"));
}

test "the oldest go once there are too many, and other files stay" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    try fixture.tmp.dir.createDir(testing.io, "logs", .default_dir);
    for ([_][]const u8{ "logs/game-errors.txt", "logs/crash-mine.txt" }) |name| {
        try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = "" });
    }
    // The first two in the same second.
    const first = (try fixture.keepOne(test_end)).?;
    const second = (try fixture.keepOne(test_end)).?;
    for (0..most_kept) |index| {
        var end = test_end;
        end.ended = test_time.addDuration(.fromSeconds(@intCast(60 + index)));
        _ = try fixture.keepOne(end);
    }
    for ([_][]const u8{ first, second }) |path| {
        try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, path, .{}));
    }
    var logs = try fixture.tmp.dir.openDir(testing.io, "logs", .{ .iterate = true });
    defer logs.close(testing.io);
    var count: usize = 0;
    var entries = logs.iterate();
    while (try entries.next(testing.io)) |_| count += 1;
    try testing.expectEqual(most_kept + 2, count);
    try logs.access(testing.io, "crash-mine.txt", .{});
}

test "a log from before the run is left out" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "engine.log", .data = "info: another day" });
    var end = test_end;
    end.started = Io.Timestamp.now(testing.io, .real).addDuration(.fromSeconds(60));
    const text = try fixture.read((try fixture.keepOne(end)).?);
    try testing.expect(std.mem.find(u8, text, "another day") == null);
}

test "where nothing can be kept, the engine's own log is the one to read" {
    var fixture: Fixture = .init();
    defer fixture.deinit();
    // A file stands where the folder goes.
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "logs", .data = "" });
    try testing.expectEqual(null, try fixture.keepOne(test_end));
    try fixture.tmp.dir.writeFile(testing.io, .{ .sub_path = "engine.log", .data = "info: hello\n" });
    try testing.expectEqualStrings((try fixture.source()).log, (try fixture.keepOne(test_end)).?);
}

test reason {
    try testing.expectEqualStrings("NotAHog", reason("info: a\nerror: NotAHog\n", "engine").?);
    try testing.expectEqualStrings("there is no directory x.", reason("engine: there is no directory x.\n\nHelp.\n", "engine").?);
    try testing.expectEqualStrings("index out of bounds", reason("error(sound): no device\r\npanic: index out of bounds\r\ntrace: 0x12\r\n", "engine").?);
    try testing.expectEqual(null, reason("error(sound): no device\nwarning: x\n", "engine"));
    try testing.expectEqual(null, reason("", "engine"));
}
