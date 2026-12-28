//! OpenReliant Launcher: gets OpenReliant, installs the game from the player's own discs, and starts
//! it. This file reads the command line and runs the window's frames; `app.zig` is the launcher.

const std = @import("std");

const App = @import("app.zig").App;
const cli = @import("cli.zig");
const Place = @import("core/drives.zig").Place;
const DataFolder = @import("core/data_folder.zig").DataFolder;
const desktop = @import("core/desktop.zig");
const Http = @import("core/fetch.zig").Http;
const Instance = @import("core/instance.zig").Instance;
const Launcher = @import("core/launcher.zig").Launcher;
const Log = @import("core/log.zig").Log;
const png = @import("core/png.zig");
const Settings = @import("core/settings.zig").Settings;
const Target = @import("core/releases.zig").Target;
const strings = @import("core/strings.zig");
const system = @import("core/system.zig");
const games = @import("games/registry.zig");
const dialog = @import("platform/dialog.zig");
const drives = @import("platform/drives.zig");
const shortcut = @import("platform/shortcut.zig");
const user_folder = @import("platform/user_folder.zig");
const window_file = @import("platform/window.zig");
const Window = window_file.Window;
const fonts = @import("ui/fonts.zig");
const gui = @import("ui/gui.zig");
const theme = @import("ui/theme.zig");

const version: []const u8 = @import("build_options").version;

/// The frames drawn before a picture is taken, which ImGui needs to settle its layout.
const frames_before_picture = 3;

/// How long a launcher waits for the one that already runs to show its window.
const patience: std.Io.Duration = .fromSeconds(5);

/// How long a launcher that closes waits for what only reads, once what writes has stopped.
const closing_patience: std.Io.Duration = .fromSeconds(2);

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const usage = try strings.fill(arena, strings.launcher.usage, .{ .screens = cli.screen_names });
    const command = cli.parse(if (args.len > 0) args[1..] else args) catch {
        std.debug.print("{s}", .{usage});
        return 2;
    };
    const options = switch (command) {
        .run => |options| options,
        .version => return print(io, strings.launcher.name ++ " " ++ version ++ "\n"),
        .help => return print(io, usage),
    };

    // A full path, since other programs are given files of the folder.
    const folder: ?DataFolder = if (options.data_dir) |path|
        .{ .path = try std.fs.path.resolve(arena, &.{ try std.process.currentPathAlloc(io, arena), path }) }
    else if (options.screenshot != null)
        null
    else if (try user_folder.find(arena)) |path|
        .{ .path = path }
    else
        null;
    // A picture is taken beside a launcher that runs.
    var instance: ?Instance = if (options.screenshot != null) null else if (folder) |place| enter: {
        window_file.letOthersInFront();
        const entered = Instance.enter(io, place.path, patience) catch |err| {
            // Better two launchers than none.
            std.log.warn("can't tell whether another launcher runs: {t}", .{err});
            break :enter null;
        };
        switch (entered) {
            .alone => |alone| break :enter alone,
            .called => return 0,
            .silent => {
                std.log.err("another launcher runs, and doesn't answer", .{});
                // Started from a shortcut, the player sees no console.
                window_file.warn(strings.launcher.silent_title, strings.launcher.silent);
                return 1;
            },
        }
    } else null;
    defer if (instance) |*own| own.leave();
    var settings: Settings = try .load(init.gpa, io, folder);
    defer settings.deinit();
    if (settings.unread) |err| std.log.warn("can't read the settings: {t}", .{err});

    var window: Window = try .open(.{
        .title = strings.launcher.name,
        .width = @floatFromInt(options.width),
        .height = @floatFromInt(options.height),
        .scale = options.windowScale(),
        .hidden = options.screenshot != null,
    });
    defer window.close();
    giveIcon(arena, &window);
    fonts.load();

    var http: Http = .init(init.gpa, io);
    defer http.deinit();
    var launcher: Launcher = try .init(init.gpa, io, window_file.wake, &settings, &games.all);
    var launcher_ended = false;
    defer if (!launcher_ended) launcher.deinit();
    launcher.network = http.network();
    launcher.system = system.major();
    // A picture leaves no trace.
    var log: ?Log = if (options.screenshot != null) null else if (folder) |place| try .init(init.gpa, io, place) else null;
    defer if (log) |*own| own.deinit();
    launcher.log = if (log) |*own| own else null;
    try launcher.note(strings.launcher_log.started, .{ .name = strings.launcher.name, .version = version, .system = try std.fmt.allocPrint(arena, "{f}", .{Target.host}) });
    launcher.drives.mounted = .{ .listFn = mountedDiscs };
    launcher.guarded = try guardedPlaces(arena, io);
    // A data folder of its own, for development, keeps its games in it too.
    if (options.data_dir == null) launcher.games_folder = try user_folder.games(arena);
    launcher.plays_at_start = options.play;
    // Only for the user's own launcher: a shortcut doesn't carry a data folder for development.
    var desk: ?Desk = if (options.data_dir != null or options.screenshot != null) null else Desk.find(arena, io);
    if (desk) |*own| launcher.shortcut.maker = own.maker();
    // A picture shows a screen, and does nothing else.
    if (options.screenshot == null) try launcher.begin();
    var app: App = .{
        .launcher = &launcher,
        .window = &window,
        .instance = if (instance) |*own| own else null,
        .version = version,
        .dialog = .init(init.gpa),
        .screen = options.screen,
    };
    defer app.dialog.deinit();
    const background = theme.vec4(theme.ground);
    var styled_for: ?f32 = null;
    var frame: usize = 0;
    while (!window.close_asked) {
        const visible = window.readEvents();
        try app.update();
        if (!visible) continue;
        if (styled_for != window.scale) {
            theme.apply(window.scale);
            gui.scale = window.scale;
            styled_for = window.scale;
        }
        gui.newFrame();
        window.beginFrame();
        try app.frame();
        frame += 1;
        // The picture waits for what the launcher reads.
        if (options.screenshot) |path| if (frame > frames_before_picture and app.isSettled()) {
            try window.save(background, path);
            break;
        };
        window.endFrame(background);
    }
    if (options.screenshot == null) {
        // What follows may take a moment, which the player doesn't watch.
        window.hide();
        launcher.stop();
        launcher_ended = true;
        var ended: std.Io.Event = .unset;
        if (!endWithin(io, &launcher, &ended, closing_patience)) {
            if (log) |*own| own.add(strings.launcher_log.left_waiting);
            // Its end stops the calls to the system that can't be stopped otherwise.
            std.process.exit(0);
        }
    }
    return 0;
}

/// Frees what `launcher` holds, once `stop` was called, and says whether that was over within
/// `limit`. What is left then waits for a call to the system that can't be stopped, such as a search
/// for a server on Windows or a drive that is slow to answer, and holds nothing that matters.
/// `ended` must outlive the program.
fn endWithin(io: std.Io, launcher: *Launcher, ended: *std.Io.Event, limit: std.Io.Duration) bool {
    const Ending = struct {
        fn run(own: *Launcher, done: *std.Io.Event, ending_io: std.Io) void {
            own.deinit();
            done.set(ending_io);
        }
    };
    var ending = io.concurrent(Ending.run, .{ launcher, ended, io }) catch {
        launcher.deinit();
        return true;
    };
    ended.waitTimeout(io, .{ .duration = .{ .raw = limit, .clock = .awake } }) catch return false;
    ending.await(io);
    return true;
}

/// Gives the core what the system says of the drives.
fn mountedDiscs(_: ?*anyopaque, arena: std.mem.Allocator, io: std.Io) (std.mem.Allocator.Error || std.Io.Cancelable)![]const Place {
    const found = try drives.list(arena, io);
    const places = try arena.alloc(Place, found.len);
    for (places, found) |*place, disc| place.* = .{ .path = disc.path, .disc = disc.disc };
    return places;
}

/// Makes the shortcut on the desktop: it starts this program with `--play`.
const Desk = struct {
    system: shortcut.System,
    program: []const u8,

    /// Null where the system takes no shortcut, or the program can't tell where it is.
    fn find(arena: std.mem.Allocator, io: std.Io) ?Desk {
        const kind = shortcut.host orelse return null;
        const program = std.process.executablePathAlloc(io, arena) catch |err| {
            std.log.warn("can't tell where the launcher is, for a shortcut: {t}", .{err});
            return null;
        };
        return .{ .system = kind, .program = program };
    }

    fn maker(desk: *Desk) desktop.Maker {
        return .{ .context = desk, .makeFn = make, .removeFn = remove };
    }

    fn make(context: ?*anyopaque, arena: std.mem.Allocator, io: std.Io, name: []const u8) desktop.MakeError![]const u8 {
        const desk: *Desk = @ptrCast(@alignCast(context.?));
        const folder = try user_folder.desktop(arena) orelse return error.NoDesktop;
        return shortcut.place(arena, io, desk.system, folder, .{ .name = name, .program = desk.program, .arguments = &.{"--play"} }) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.NameTaken => error.NameTaken,
            error.Unwritable => error.Unwritable,
        };
    }

    fn remove(context: ?*anyopaque, io: std.Io, path: []const u8) void {
        const desk: *Desk = @ptrCast(@alignCast(context.?));
        shortcut.remove(io, desk.system, path);
    }
};

/// What the launcher must never delete, whatever its settings say: the user's folders, and itself.
fn guardedPlaces(arena: std.mem.Allocator, io: std.Io) ![]const []const u8 {
    const own = std.process.executablePathAlloc(io, arena) catch |err| {
        std.log.warn("can't tell where the launcher is: {t}", .{err});
        return user_folder.places(arena);
    };
    return std.mem.concat(arena, []const u8, &.{ try user_folder.places(arena), &.{own} });
}

/// OpenReliant's icon (`assets/icon`), at the size for a display at 100% and at the size for one at
/// 200%. On Windows the program carries it, and the window takes it from there.
const icons = [_][]const u8{ @embedFile("openreliant-256.png"), @embedFile("openreliant-512.png") };

/// The most memory a picture of the icon takes once read: 512 by 512, at 4 bytes each.
const most_icon = 512 * 512 * 4;

/// Gives the window the icon, where the system takes it from the window: macOS, which shows it in the
/// Dock too, and Linux.
fn giveIcon(arena: std.mem.Allocator, window: *Window) void {
    if (@import("builtin").os.tag == .windows) return;
    var sizes: [icons.len]Window.Icon = undefined;
    for (&sizes, icons) |*size, file| {
        const picture = png.read(arena, file, most_icon) catch |err| return std.log.warn("can't read the icon: {t}", .{err});
        size.* = .{ .width = picture.width, .height = picture.height, .rgba = picture.rgba };
    }
    window.setIcon(&sizes);
}

test icons {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    for (icons, [_]u32{ 256, 512 }) |file, side| {
        const picture = try png.read(memory.allocator(), file, most_icon);
        try std.testing.expectEqual([2]u32{ side, side }, [2]u32{ picture.width, picture.height });
    }
}

fn print(io: std.Io, text: []const u8) !u8 {
    try std.Io.File.stdout().writeStreamingAll(io, text);
    return 0;
}

test {
    _ = @import("tests.zig");
}
