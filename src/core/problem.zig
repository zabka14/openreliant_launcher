//! What went wrong, for a screen to show: what happened, why, and what the player can do.

const std = @import("std");
const Allocator = std.mem.Allocator;

const engines = @import("engines.zig");
const Game = @import("game.zig").Game;
const stand_in = @import("stand_in.zig");
const strings = @import("strings.zig");

pub const Problem = union(enum) {
    /// The folder doesn't hold the game: `file` is the first missing.
    file_missing: struct { folder: []const u8, file: []const u8 },
    no_folder: []const u8,
    folder_unreadable: struct { folder: []const u8, err: anyerror },
    /// The program at this path didn't answer as the engine.
    not_engine: []const u8,
    engine_too_old: engines.Version,
    engine_unstartable: struct { program: []const u8, err: anyerror },
    game_unstartable: struct { program: []const u8, err: anyerror },
    /// The game ended with an error, for this reason in the engine's words when it gave one.
    game_failed: ?[]const u8,
    /// The settings can't be written.
    not_kept: anyerror,
    /// The folder is that of another installation.
    already_listed: []const u8,
    /// The disk that holds `folder` lacks room for a copy: both in bytes.
    no_room: struct { folder: []const u8, needed: u64, free: u64 },
    /// The game wasn't copied, because of this file or folder.
    copy_failed: struct { path: []const u8, err: anyerror },
    /// The folder of a copy that stopped couldn't be removed.
    copy_left: []const u8,
    /// The system opened no program for this file or page, for this reason of its own.
    not_opened: struct { what: []const u8, why: []const u8 },
    /// The system's dialog didn't open, for this reason of its own.
    no_dialog: []const u8,
    no_thread: anyerror,

    /// The problem in words, for the player of `game`.
    pub fn words(problem: Problem, arena: Allocator, game: *const Game) Allocator.Error![]const u8 {
        const texts = strings.problems;
        const engine = game.engine;
        return switch (problem) {
            .file_missing => |what| strings.fill(arena, texts.file_missing, .{ .folder = what.folder, .game = game.name, .file = what.file }),
            .no_folder => |folder| strings.fill(arena, texts.no_folder, .{ .folder = folder, .game = game.name }),
            .folder_unreadable => |what| strings.fill(arena, texts.folder_unreadable, .{ .folder = what.folder, .reason = strings.reason(what.err) }),
            .not_engine => |program| strings.fill(arena, texts.not_engine, .{ .file = std.fs.path.basename(program), .engine = engine.name, .program = engine.program }),
            .engine_too_old => |version| strings.fill(arena, texts.engine_too_old, .{
                .engine = engine.name,
                .version = try std.fmt.allocPrint(arena, "{f}", .{version}),
                .minimum = try std.fmt.allocPrint(arena, "{f}", .{engine.minimum}),
            }),
            .engine_unstartable => |what| strings.fill(arena, texts.engine_unstartable, .{ .file = std.fs.path.basename(what.program), .reason = strings.reason(what.err) }),
            .game_unstartable => |what| strings.fill(arena, texts.game_unstartable, .{ .game = game.name, .file = what.program, .engine = engine.name, .reason = strings.reason(what.err) }),
            .game_failed => |why| if (why) |given|
                strings.fill(arena, texts.game_failed_why, .{ .game = game.name, .reason = given })
            else
                strings.fill(arena, texts.game_failed, .{ .game = game.name }),
            .not_kept => |err| strings.fill(arena, texts.not_kept, .{ .reason = strings.reason(err) }),
            .already_listed => |folder| strings.fill(arena, texts.already_listed, .{ .folder = folder }),
            .no_room => |what| strings.fill(arena, texts.no_room, .{
                .folder = what.folder,
                .needed = try strings.size(arena, what.needed),
                .free = try strings.size(arena, what.free),
            }),
            .copy_failed => |what| strings.fill(arena, texts.copy_failed, .{ .game = game.name, .path = what.path, .reason = strings.reason(what.err) }),
            .copy_left => |folder| strings.fill(arena, texts.copy_left, .{ .game = game.name, .folder = folder }),
            .not_opened => |what| strings.fill(arena, texts.not_opened, .{ .what = what.what, .reason = what.why }),
            .no_dialog => |why| strings.fill(arena, texts.no_dialog, .{ .reason = why }),
            .no_thread => |err| strings.fill(arena, texts.no_thread, .{ .reason = strings.reason(err) }),
        };
    }
};

test "a problem says what happened, why, and what to do" {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const old: Problem = .{ .engine_too_old = try .parse("1.0.2") };
    try std.testing.expectEqualStrings(
        "Stand-in Engine 1.0.2 is too old for this launcher. Get version 1.1.0-rc.3 or later.",
        try old.words(arena, &stand_in.game),
    );
    const missing: Problem = .{ .file_missing = .{ .folder = "/games/here", .file = "game.dat" } };
    try std.testing.expectEqualStrings(
        "/games/here doesn't hold Stand-in Game: game.dat is missing. Choose the folder the game is installed in.",
        try missing.words(arena, &stand_in.game),
    );
}
