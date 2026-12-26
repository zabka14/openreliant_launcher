//! The tests of what the launcher does with its window when the game starts and ends. They run where
//! there is no screen.

const std = @import("std");
const testing = std.testing;

const App = @import("app.zig").App;
const Launcher = @import("core/launcher.zig").Launcher;
const Settings = @import("core/settings.zig").Settings;
const stand_in = @import("core/stand_in.zig");
const Window = @import("platform/window.zig").Window;

/// The launcher with its window, where there is no screen, with the stand-in game and its engine.
const Fixture = struct {
    program: stand_in.Program,
    settings: Settings,
    launcher: Launcher,
    window: Window,
    app: App,

    fn create() !*Fixture {
        const fixture = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(fixture);
        fixture.program = try .create("engine");
        errdefer fixture.program.destroy();
        try fixture.program.reply("version", .{ .stdout = "engine 1.1.0-rc.9\n" });
        try fixture.program.tmp.dir.createDir(testing.io, "game", .default_dir);
        try fixture.program.tmp.dir.writeFile(testing.io, .{ .sub_path = "game/game.dat", .data = "" });
        try fixture.open();
        errdefer fixture.close();
        try fixture.launcher.pickFolder(try fixture.path("game"));
        try fixture.wait(.idle);
        try fixture.launcher.pickEngine(fixture.program.path);
        try fixture.wait(.idle);
        return fixture;
    }

    fn destroy(fixture: *Fixture) void {
        fixture.close();
        fixture.program.destroy();
        testing.allocator.destroy(fixture);
    }

    fn open(fixture: *Fixture) !void {
        fixture.settings = try .load(testing.allocator, testing.io, .{ .path = try fixture.path("data") });
        errdefer fixture.settings.deinit();
        fixture.launcher = try .init(testing.allocator, testing.io, null, &fixture.settings, &.{&stand_in.game});
        errdefer fixture.launcher.deinit();
        fixture.launcher.start_delay = .zero;
        fixture.window = try .open(.{ .title = "", .width = 960, .height = 600, .screenless = true });
        fixture.app = .{ .launcher = &fixture.launcher, .window = &fixture.window, .version = "0.1.0", .dialog = .init(testing.allocator) };
    }

    fn close(fixture: *Fixture) void {
        fixture.app.dialog.deinit();
        fixture.window.close();
        fixture.launcher.deinit();
        fixture.settings.deinit();
    }

    fn path(fixture: *Fixture, name: []const u8) ![]const u8 {
        return std.fs.path.join(fixture.program.arena(), &.{ fixture.program.folder, name });
    }

    /// Lets time pass until nothing goes on, or the window is away, or the launcher ends.
    fn wait(fixture: *Fixture, until: enum { idle, away, closed }) !void {
        for (0..2000) |_| {
            try fixture.app.update();
            const launcher = &fixture.launcher;
            if (switch (until) {
                .idle => launcher.surveying == null and launcher.checking == null and launcher.starting == null and !launcher.gameRuns(),
                .away => fixture.window.away,
                .closed => fixture.window.close_asked,
            }) return;
            try testing.io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }
};

test "a launcher that closes when the game starts ends with it, and comes back to explain a crash" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    try fixture.launcher.setPreference(.while_playing, .{ .choice = "close" });
    try fixture.program.reply("play", .{ .stderr = "error: Broken\n", .exit = 1 });
    try fixture.program.hold();
    try fixture.launcher.play();
    try fixture.wait(.away);
    try testing.expect(!fixture.window.readEvents());
    try testing.expect(!fixture.window.close_asked);
    try fixture.program.release();
    try fixture.wait(.idle);
    try testing.expect(!fixture.window.away and !fixture.window.close_asked);
    try testing.expect(fixture.window.readEvents());
    try testing.expectEqualStrings("Stand-in Game stopped with an error: Broken", fixture.launcher.notice.?.text);

    try fixture.program.reply("play", .{});
    try fixture.launcher.play();
    try fixture.wait(.closed);
    try testing.expect(!fixture.launcher.gameRuns());
}

test "a launcher the player opens again during the game stays after it" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    try fixture.launcher.setPreference(.while_playing, .{ .choice = "close" });
    try fixture.program.hold();
    try fixture.launcher.play();
    try fixture.wait(.away);
    // What a second start of the launcher asks for.
    fixture.window.show();
    try testing.expect(fixture.window.readEvents());
    try fixture.program.release();
    try fixture.wait(.idle);
    try testing.expect(!fixture.window.close_asked and !fixture.window.away);
}

test "a game that crashes each time it starts by itself leaves the player in the launcher" {
    const fixture: *Fixture = try .create();
    defer fixture.destroy();
    try fixture.launcher.setPreference(.while_playing, .{ .choice = "close" });
    try fixture.launcher.setPreference(.start_game, .{ .toggle = true });
    try fixture.program.reply("play", .{ .exit = 1 });
    for (0..2) |_| {
        fixture.close();
        try fixture.open();
        try fixture.launcher.begin();
        try testing.expect(fixture.launcher.starting != null);
        try fixture.wait(.idle);
        try testing.expect(!fixture.window.away and !fixture.window.close_asked);
        try testing.expect(fixture.launcher.notice != null);
    }
    // One that ends well closes the launcher, and doesn't start again.
    try fixture.program.reply("play", .{});
    fixture.close();
    try fixture.open();
    try fixture.launcher.begin();
    try fixture.wait(.closed);
    try testing.expect(!fixture.launcher.gameRuns());
}
