//! The launcher's command line. A player needs only `--play`, which the shortcut on the desktop gives;
//! the other options are for development.

const std = @import("std");

const Screen = @import("screens/screens.zig").Screen;

pub const Options = struct {
    /// The folder for the launcher's files, in place of the user's.
    data_dir: ?[]const u8 = null,
    /// Draws without showing a window, saves the picture here and exits.
    screenshot: ?[:0]const u8 = null,
    screen: Screen = .home,
    /// The window's size in the design's pixels, before the scale.
    width: u16 = 960,
    height: u16 = 600,
    scale: ?f32 = null,
    /// Starts the game as soon as it is ready, as the preference StartGame does, for this opening only.
    /// The player's preference stays as it is.
    play: bool = false,

    /// The display's scale is the window's, but pictures are the same on every display.
    pub fn windowScale(options: Options) ?f32 {
        return options.scale orelse if (options.screenshot != null) 1 else null;
    }
};

pub const Command = union(enum) {
    run: Options,
    version,
    help,
};

pub const Error = error{Usage};

/// Reads the arguments that follow the program's name.
pub fn parse(args: []const [:0]const u8) Error!Command {
    var options: Options = .{};
    var index: usize = 0;
    while (index < args.len) {
        const name = std.meta.stringToEnum(Name, args[index]) orelse return error.Usage;
        switch (name) {
            .@"--version" => return .version,
            .@"--help" => return .help,
            // The only option without a value.
            .@"--play" => {
                options.play = true;
                index += 1;
                continue;
            },
            else => {},
        }
        if (index + 1 == args.len) return error.Usage;
        const value = args[index + 1];
        if (value.len == 0) return error.Usage;
        index += 2;
        switch (name) {
            .@"--version", .@"--help", .@"--play" => unreachable,
            .@"--data-dir" => options.data_dir = value,
            .@"--screenshot" => {
                if (!std.ascii.endsWithIgnoreCase(value, ".png") and !std.ascii.endsWithIgnoreCase(value, ".bmp")) return error.Usage;
                options.screenshot = value;
            },
            .@"--screen" => options.screen = std.meta.stringToEnum(Screen, value) orelse return error.Usage,
            .@"--size" => {
                const width, const height = std.mem.cutScalar(u8, value, 'x') orelse return error.Usage;
                options.width = try readSize(width);
                options.height = try readSize(height);
            },
            .@"--scale" => {
                const scale = std.fmt.parseFloat(f32, value) catch return error.Usage;
                if (!(scale >= 0.5 and scale <= 4)) return error.Usage;
                options.scale = scale;
            },
        }
    }
    return .{ .run = options };
}

const Name = enum { @"--version", @"--help", @"--play", @"--data-dir", @"--screenshot", @"--screen", @"--size", @"--scale" };

fn readSize(text: []const u8) Error!u16 {
    const size = std.fmt.parseInt(u16, text, 10) catch return error.Usage;
    return if (size >= 1 and size <= 8192) size else error.Usage;
}

/// The names `--screen` takes.
pub const screen_names = names: {
    var list: []const u8 = "";
    for (std.meta.fieldNames(Screen), 0..) |name, index| list = list ++ (if (index == 0) "" else ", ") ++ name;
    break :names list;
};

test "without options the launcher opens its home screen" {
    try std.testing.expectEqual(Command{ .run = .{} }, try parse(&.{}));
    try std.testing.expectEqual(null, (Options{}).windowScale());
}

test "each option is read" {
    const options = (try parse(&.{ "--data-dir", "data", "--screenshot", "home.png", "--screen", "home", "--size", "800x500", "--scale", "1.5" })).run;
    try std.testing.expectEqualStrings("data", options.data_dir.?);
    try std.testing.expectEqualStrings("home.png", options.screenshot.?);
    try std.testing.expectEqual(800, options.width);
    try std.testing.expectEqual(500, options.height);
    try std.testing.expectEqual(1.5, options.windowScale().?);
    try std.testing.expectEqual(1, (try parse(&.{ "--screenshot", "a.BMP" })).run.windowScale().?);
    try std.testing.expectEqual(Command.version, try parse(&.{"--version"}));
    try std.testing.expectEqual(Command.help, try parse(&.{"--help"}));
}

test "--play starts the game, with other options or alone" {
    try std.testing.expect((try parse(&.{"--play"})).run.play);
    const options = (try parse(&.{ "--data-dir", "data", "--play", "--scale", "2" })).run;
    try std.testing.expect(options.play);
    try std.testing.expectEqualStrings("data", options.data_dir.?);
    try std.testing.expectEqual(2, options.scale.?);
    try std.testing.expect(!(try parse(&.{})).run.play);
}

test "what isn't an option is refused" {
    for ([_][]const [:0]const u8{
        &.{"--unknown"},               &.{"file"},
        &.{"--data-dir"},              &.{ "--data-dir", "" },
        &.{ "--screenshot", "a.jpg" }, &.{ "--screen", "nowhere" },
        &.{ "--size", "800" },         &.{ "--size", "0x500" },
        &.{ "--scale", "nan" },        &.{ "--scale", "9" },
    }) |args| try std.testing.expectError(error.Usage, parse(args));
}
