//! A game, an engine and a program that don't exist, for the tests of what works on any of them.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const contract = @import("game.zig");
const Game = contract.Game;
const disk = @import("disk.zig");
const drives = @import("drives.zig");
const Engine = @import("engines.zig").Engine;
const installs = @import("install.zig");
const launch_options = @import("launch_options.zig");
const Option = @import("options.zig").Option;
const Setting = @import("game_settings.zig").Setting;
const Mods = @import("mods.zig").Description;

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

    /// Makes it write these files, each a name and what it holds, in the folder that it is given when it
    /// is asked for `name`, in place of those it wrote before.
    pub fn makes(program: *Program, name: []const u8, files: []const [2][]const u8) !void {
        const folder = try std.mem.concat(program.arena(), u8, &.{ name, ".files" });
        try program.tmp.dir.deleteTree(testing.io, folder);
        if (files.len == 0) return;
        try program.tmp.dir.createDir(testing.io, folder, .default_dir);
        for (files) |file| try program.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(program.arena(), &.{ folder, file[0] }), .data = file[1] });
    }

    /// The arguments it was last given when it was asked for `name`. Null when it never was.
    pub fn argumentsOf(program: *Program, name: []const u8) !?[]const u8 {
        const file = try std.mem.concat(program.arena(), u8, &.{ name, ".arguments.txt" });
        return program.tmp.dir.readFileAlloc(testing.io, file, program.arena(), .unlimited) catch |err| if (err == error.FileNotFound) null else err;
    }

    /// What it does from now on when asked for `name`: `version`, `install`, `translate` or `play`.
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

    /// Makes it start another program, which stays as long as it is held.
    pub fn startAnother(program: *Program) !void {
        try program.tmp.dir.writeFile(testing.io, .{ .sub_path = "starts", .data = "" });
    }

    /// Waits for the other program to run.
    pub fn waitAnother(program: *Program) !void {
        try program.waitFor("another.txt");
    }

    /// The arguments it was last given, one on each line, once it has started.
    pub fn arguments(program: *Program) ![]const u8 {
        try program.waitFor("arguments.txt");
        return program.tmp.dir.readFileAlloc(testing.io, "arguments.txt", program.arena(), .unlimited);
    }

    /// The arguments of each install it was asked for, one after the other. Read once one has ended.
    pub fn installs(program: *Program) ![]const u8 {
        try program.waitFor("installs.txt");
        return program.tmp.dir.readFileAlloc(testing.io, "installs.txt", program.arena(), .unlimited);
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

/// Puts a file that holds `text` in the place of `name`, which a job may be reading. It is written under
/// another name first, so that the job never reads a part of each.
pub fn replaceFile(folder: Io.Dir, name: []const u8, text: []const u8) !void {
    try folder.writeFile(testing.io, .{ .sub_path = "next", .data = text });
    try folder.rename("next", folder, name, testing.io);
}

/// Drives to put the stand-in game's discs in, each a folder of a temporary one.
/// Where the drive is whose disc the system hasn't mounted.
pub const unmounted_device = "/dev/sr0";

pub const Drives = struct {
    memory: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    folder: []const u8,
    /// How often the list was asked for.
    lists: std.atomic.Value(usize) = .init(0),
    /// Whether one more drive holds a disc that the system hasn't mounted. Set before the first look.
    unmounted: bool = false,

    pub fn init() !Drives {
        var memory: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer memory.deinit();
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", memory.allocator());
        return .{ .memory = memory, .tmp = tmp, .folder = folder };
    }

    pub fn deinit(all: *Drives) void {
        all.tmp.cleanup();
        all.memory.deinit();
    }

    /// Puts in the drive `name` a disc whose text is `text`, a key of `disc_texts`, in place of the one
    /// it holds.
    pub fn insert(all: *Drives, name: []const u8, text: []const u8) !void {
        try all.tmp.dir.createDirPath(testing.io, name);
        try replaceFile(all.tmp.dir, try std.fs.path.join(all.memory.allocator(), &.{ name, disc_file }), text);
    }

    pub fn eject(all: *Drives, name: []const u8) !void {
        try all.tmp.dir.deleteTree(testing.io, name);
    }

    /// The path of the drive `name`.
    pub fn path(all: *Drives, name: []const u8) ![]const u8 {
        return std.fs.path.join(all.memory.allocator(), &.{ all.folder, name });
    }

    pub fn mounted(all: *Drives) drives.Mounted {
        return .{ .context = all, .listFn = list };
    }

    fn list(context: ?*anyopaque, arena: Allocator, io: Io) contract.InspectError![]const drives.Place {
        const all: *Drives = @ptrCast(@alignCast(context.?));
        defer _ = all.lists.fetchAdd(1, .monotonic);
        var places: std.ArrayList(drives.Place) = .empty;
        for ("defg") |letter| {
            const root = try std.fs.path.join(arena, &.{ all.folder, &.{letter} });
            const text = disk.readFile(io, Io.Dir.cwd(), try std.fs.path.join(arena, &.{ root, disc_file }), arena, .limited(4096)) catch |err| switch (err) {
                error.Canceled, error.OutOfMemory => |other| return other,
                else => continue,
            };
            try places.append(arena, .{ .path = root, .disc = std.hash.Wyhash.hash(0, text) });
        }
        if (all.unmounted) try places.append(arena, .{ .path = unmounted_device, .disc = 0, .mounted = false });
        return places.items;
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
    .systems = &.{.{ .os = builtin.os.tag, .major = 10, .name = "System 10" }},
    .log = "engine.log",
    .report = "https://example.com/report",
    .issues = "https://example.com/issues",
};

/// A game made of one file, `game.dat`, which comes on two discs. A file whose text is a key of
/// `disc_texts` is an image of one, once there is an engine to read it, and one that starts with
/// `describes` is for the image beside it that it names.
pub const game: Game = .{
    .id = "stand-in",
    .name = "Stand-in Game",
    .engine = &engine,
    .media = &.{ .{ .name = "Disc 1" }, .{ .name = "Disc 2" } },
    .images = "img",
    .options = &options,
    .inspect = inspect,
    .folder = "Stand-in",
    .room = room,
    .install = install,
    .completion = .{ .lacks = "the films", .text_medium = 0, .missing = missing, .run = complete },
    .arguments = arguments,
    .launch_options = &.{ &quick, &more, &level, &bare, &only },
    .listings = &.{.{ .label = "Things", .explanation = "What there is", .arguments = listThings }},
    .settings = .{ .file = "game.ini", .settings = &.{ loud, music, fast } },
    .mods = &mods,
};

/// Mods as another game might have them.
pub const mods: Mods = .{
    .folder = "mods",
    .archive_extension = ".pak",
    .checksum_extension = ".sum",
    .manifest = "mod.ini",
    .manifest_layout = .{
        .section = "Mod",
        .name = "Name",
        .version = "Version",
        .author = "Author",
        .description = "Description",
        .url = "Url",
        .engine = "Engine",
        .requires = "Requires",
        .files_section = "Text",
        .files = &.{"Strings"},
    },
    .picture = "mod.png",
    .own_files = &.{"license.txt"},
    .own_extensions = &.{ ".luau", ".md" },
    .order_section = "Mods",
    .downloaded_section = "Downloaded",
    .repositories = .{ .section = "Repositories", .default = .{ .name = "official", .url = "https://mods.example.test/mods.json" } },
    .most_listed = 4,
    .saved_folder = "kept",
    .saved_extension = ".dat",
};

/// The place of each in `options`.
pub const option = struct {
    pub const without_disc_2 = 0;
    pub const unknown_release = 1;
    pub const folders = 2;
    pub const translation = 3;
};
const options = [_]Option{
    .{ .field = .{ .id = "without-2", .group = "Discs", .label = "Without disc 2", .kind = .{ .toggle = false } }, .what = .{ .without = 1 } },
    .{ .field = .{ .id = "unknown", .group = "Discs", .label = "Unknown release", .kind = .{ .toggle = false } }, .what = .unknown_release },
    .{ .field = .{ .id = "folders", .group = "Discs", .label = "Folders", .kind = .{ .toggle = false } }, .what = .folders },
    .{ .field = .{ .id = "translation", .group = "Text", .label = "Translation", .kind = .{ .path = .either } }, .what = .translation },
};

pub const loud: Setting = .{
    .page = "Sound",
    .section = "Sound",
    .key = "Loud",
    .field = .{ .id = "loud", .group = "Sound", .label = "Loudness", .kind = .{ .range = .{ .min = 0, .max = 127, .default = 127 } } },
};
pub const music: Setting = .{
    .page = "Sound",
    .section = "Sound",
    .key = "Music",
    .field = .{ .id = "music", .group = "Sound", .label = "Music", .kind = .{ .range = .{ .min = 0, .max = 127, .default = 80 } } },
};

pub const fast: Setting = .{
    .page = "Look",
    .section = "Look",
    .key = "Fast",
    .field = .{ .id = "fast", .group = "Look", .label = "Fast", .kind = .{ .toggle = false } },
};

pub const quick: launch_options.Option = .{
    .lasts = .installation,
    .field = .{ .id = "quick", .group = launch_options.Lasts.installation.heading(), .label = "Quick start", .kind = .{ .toggle = false } },
};
pub const more: launch_options.Option = .{
    .lasts = .installation,
    .field = .{ .id = "more", .group = launch_options.Lasts.installation.heading(), .label = "More", .kind = .{ .text = "" } },
};
/// Takes no text but a number.
pub const level: launch_options.Option = .{
    .lasts = .start,
    .field = .{ .id = "level", .group = launch_options.Lasts.start.heading(), .label = "Level", .kind = .{ .text = "" } },
    .refuse = refuseLevel,
};

/// The game without its mods.
pub const bare: launch_options.Option = .{
    .lasts = .start,
    .field = .{ .id = "bare", .group = launch_options.Lasts.start.heading(), .label = "Bare", .kind = .{ .toggle = false } },
};

/// Names mods.
pub const only: launch_options.Option = .{
    .lasts = .start,
    .names_mods = true,
    .idle_with = &bare,
    .field = .{ .id = "only", .group = launch_options.Lasts.start.heading(), .label = "Only", .kind = .{ .text = "" } },
};

fn refuseLevel(text: []const u8) ?[]const u8 {
    return if (std.fmt.parseInt(u16, text, 10)) |_| null else |_| "It takes a number.";
}

pub const releases = [_]contract.Release{
    .{ .name = "First release" },
    .{ .name = "Small release", .one_medium = true },
    // No disk has the room for it.
    .{ .name = "Huge release", .one_medium = true },
};

fn room(request: contract.Request) u64 {
    return if (request.release == @as(?*const contract.Release, &releases[2])) std.math.maxInt(u64) / 2 else 1000;
}

/// What an install of the stand-in game does, and how it ends. A test that changes it puts it back.
pub var script: Script = .{};

pub const Script = struct {
    acts: []const Act = &.{ .{ .step = 0 }, .{ .say = "  game.dat" }, .make_game, .{ .step = 1 } },
    outcome: installs.Outcome = .done,

    pub const Act = union(enum) {
        step: usize,
        say: []const u8,
        progress: installs.Progress,
        whole: usize,
        /// Makes the game's file in the folder.
        make_game,
        warn: installs.Warning,
        /// Says what the install was asked for: its media, its release and its translation.
        tell_request,
        /// Says which program is the engine.
        tell_engine,
        /// Asks for a medium, and says what it got.
        ask: usize,
        /// Has the settings name a folder of this name in the game's, as one that is about to be made.
        make_folder: []const u8,
        /// Tells that the folder of this name in the game's couldn't be removed.
        leave_folder: []const u8,
        /// Runs until the install is cancelled.
        stay,
    };
};

fn install(run: *installs.Run, order: contract.Order) contract.InspectError!installs.Outcome {
    const io = run.job.io;
    try run.steps(&.{ .{ .label = "Unpack" }, .{ .label = "Copy" } });
    for (order.whole) |medium| try run.line(try std.fmt.allocPrint(run.job.arena(), "medium {d} is there", .{medium}));
    for (script.acts) |act| switch (act) {
        .step => |index| try run.step(index),
        .say => |text| try run.line(text),
        .progress => |progress| try run.progress(progress.done, progress.total),
        .make_game => {
            const file = try std.fs.path.join(run.job.arena(), &.{ order.folder, "game.dat" });
            Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = "" }) catch |err| return switch (err) {
                error.Canceled => |canceled| canceled,
                else => |other| .{ .failed = .{ .why = .{ .unwritable = other } } },
            };
        },
        .whole => |medium| try run.whole(medium),
        .warn => |warning| try run.warn(warning),
        .tell_engine => try run.line(order.engine),
        .tell_request => {
            var text: std.ArrayList(u8) = .empty;
            for (order.request.sources) |source| try text.print(run.job.arena(), "{d} ", .{source.medium});
            const release = if (order.request.release) |known| known.name else "unknown";
            try run.line(try std.fmt.allocPrint(run.job.arena(), "{s}{s}, {s}", .{ text.items, release, order.request.translation orelse if (order.request.original_text) "original text" else "no translation" }));
        },
        .ask => |medium| switch (try run.medium(medium)) {
            .path => |path| try run.line(path),
            .noted => {},
            .without => try run.line("without"),
        },
        .make_folder => |name| {
            const path = try std.fs.path.join(run.job.arena(), &.{ order.folder, name });
            try run.making(path);
            Io.Dir.cwd().createDirPath(io, path) catch {};
        },
        .leave_folder => |name| run.job.sendLast(.{ .left = try std.fs.path.join(run.job.arena(), &.{ order.folder, name }) }),
        .stay => while (true) try io.sleep(.fromMilliseconds(5), .awake),
    };
    return script.outcome;
}

/// The file in the game's folder that says that the game lacks what disc 2 holds.
pub const lacks_disc_2 = "no-disc-2";

fn missing(io: Io, folder: []const u8) Io.Cancelable!contract.MediaSet {
    var media: contract.MediaSet = .empty;
    var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, "{s}{c}{s}", .{ folder, std.fs.path.sep, lacks_disc_2 }) catch return media;
    if (Io.Dir.cwd().access(io, path, .{})) |_| media.set(1) else |err| if (err == error.Canceled) return error.Canceled;
    return media;
}

/// Plays `script`, and adds disc 2 when it ends well.
fn complete(run: *installs.Run, order: contract.Order) contract.InspectError!installs.Outcome {
    const outcome = try install(run, order);
    if (outcome == .done) for (order.request.sources) |source| if (source.medium == 1) {
        const file = try std.fs.path.join(run.job.arena(), &.{ order.folder, lacks_disc_2 });
        Io.Dir.cwd().deleteFile(run.job.io, file) catch {};
    };
    return outcome;
}

/// What the text of a file says it is an image of. `disc_waits` is one that takes time to read: for as
/// long as the file holds this text.
pub const disc_waits = "wait";
/// The text of one that can't be read.
pub const disc_scratched = "scratched";
/// The file with this text in a folder that holds a disc's files.
pub const disc_file = "disc.txt";
const disc_texts = std.StaticStringMap(contract.Medium.Found).initComptime(.{
    .{ "disc 1", contract.Medium.Found{ .medium = 0, .edition = .{ .known = &releases[0] } } },
    .{ "whole", contract.Medium.Found{ .medium = 0, .edition = .{ .known = &releases[1] } } },
    .{ "huge", contract.Medium.Found{ .medium = 0, .edition = .{ .known = &releases[2] } } },
    .{ "unknown", contract.Medium.Found{ .medium = 0, .edition = .{ .unknown = .{ .file = "game.cab", .size = 1234 } } } },
    .{ "disc 2", contract.Medium.Found{ .medium = 1, .edition = .untold } },
});

/// The file beside the engine that stands for a tool of it that can't be started.
pub const broken_tool = "broken";

const describes = "describes ";

fn inspectFile(arena: Allocator, io: Io, path: []const u8, program: ?[]const u8) contract.InspectError!contract.Inspection {
    const own = program orelse return .{ .nothing = .no_engine };
    const broken = try std.fs.path.join(arena, &.{ std.fs.path.dirname(own) orelse ".", broken_tool });
    if (try isThere(io, broken)) return .{ .nothing = .{ .no_tool = .{ .program = broken, .err = error.AccessDenied } } };
    for (0..2000) |_| {
        const text = disk.readFile(io, Io.Dir.cwd(), path, arena, .limited(4096)) catch |err| return switch (err) {
            error.Canceled => |canceled| canceled,
            else => .{ .unreadable = err },
        };
        if (std.mem.eql(u8, text, disc_scratched)) return .{ .unreadable = error.InputOutput };
        if (std.mem.cutPrefix(u8, text, describes)) |name| {
            const image = try std.fs.path.join(arena, &.{ std.fs.path.dirname(path).?, name });
            const there = try isThere(io, image);
            return .{ .nothing = .{ .description = if (there) .{ .image = image } else .{ .missing = name } } };
        }
        // An empty file is one that the test writes again at this moment.
        if (text.len > 0 and !std.mem.eql(u8, text, disc_waits)) return if (disc_texts.get(text)) |found| .{ .medium = found } else .{ .nothing = .not_image };
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return .{ .unreadable = error.TestTimedOut };
}

/// A cancel is told once, so one that comes here must go on to the job.
fn isThere(io: Io, path: []const u8) Io.Cancelable!bool {
    return if (Io.Dir.cwd().access(io, path, .{})) |_| true else |err| if (err == error.Canceled) error.Canceled else false;
}

fn inspect(arena: Allocator, io: Io, path: []const u8, program: ?[]const u8) contract.InspectError!contract.Inspection {
    if (Io.Dir.cwd().statFile(io, path, .{})) |stat| {
        if (stat.kind == .file) return inspectFile(arena, io, path, program);
    } else |err| if (err == error.Canceled) return error.Canceled;
    const file = try std.fs.path.join(arena, &.{ path, "game.dat" });
    Io.Dir.cwd().access(io, file, .{}) catch |err| return switch (err) {
        error.Canceled => |canceled| canceled,
        error.FileNotFound => {
            const disc = try std.fs.path.join(arena, &.{ path, disc_file });
            if (try isThere(io, disc)) {
                const found = try inspectFile(arena, io, disc, "");
                return if (found == .nothing) .{ .missing = "game.dat" } else found;
            }
            return if (try isThere(io, path)) .{ .missing = "game.dat" } else .no_folder;
        },
        else => .{ .unreadable = err },
    };
    return .{ .installed = try arena.dupe(u8, path) };
}

/// Each option chosen is given by its id, then its value.
fn arguments(arena: Allocator, folder: []const u8, chosen: []const launch_options.Chosen) Allocator.Error![]const []const u8 {
    var given: std.ArrayList([]const u8) = .empty;
    try given.appendSlice(arena, &.{ "--play", folder });
    for (chosen) |one| try given.appendSlice(arena, &.{ one.option.field.id, try launch_options.Option.write(arena, one.value) });
    return given.items;
}

fn listThings(arena: Allocator, folder: []const u8) Allocator.Error![]const []const u8 {
    return arena.dupe([]const u8, &.{ "list", folder });
}

test game {
    try testing.expect(contract.isId(game.id));
}
