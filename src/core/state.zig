//! What an installation needs before it can be played, and what the player can do with it. The state
//! isn't kept: it follows from what the folder and the engine were found to be like since the
//! launcher started.

const std = @import("std");
const Allocator = std.mem.Allocator;

const engines = @import("engines.zig");
const contract = @import("game.zig");
const Installation = @import("library.zig").Installation;
const Problem = @import("problem.zig").Problem;
const stand_in = @import("stand_in.zig");
const strings = @import("strings.zig");

pub const State = union(enum) {
    ready,
    /// It can be played, without what these media hold.
    partial: contract.MediaSet,
    /// An install into the folder didn't end.
    incomplete,
    /// The game isn't in the folder any more.
    not_found: contract.Inspection,
    /// The game can't write in its folder, for this reason. It runs, but keeps nothing.
    not_writable: anyerror,
    /// No engine was chosen, or the one that was gave this answer.
    no_engine: ?engines.Answer,
    /// It stays on this version of the engine, which isn't there.
    no_version: engines.Version,

    /// The state of `installation`, played by `engine`. Null until the launcher has looked at what
    /// decides it.
    pub fn of(installation: Installation, engine: ?engines.Installed) ?State {
        switch (installation.condition orelse return null) {
            .absent => |found| {
                // An install that stopped may have left any part of the game.
                if (!installation.incomplete or found == .no_folder) return .{ .not_found = found };
                return .incomplete;
            },
            .read_only => |why| return if (installation.incomplete) .incomplete else .{ .not_writable = why },
            .writable => if (installation.incomplete) return .incomplete,
        }
        const installed = engine orelse return if (installation.pinned) |version| .{ .no_version = version } else .{ .no_engine = null };
        return switch (installed.answer orelse return null) {
            .version => if (installation.missing.eql(.empty)) .ready else .{ .partial = installation.missing },
            .unstartable => |err| if (installation.pinned) |version| .{ .no_version = version } else .{ .no_engine = .{ .unstartable = err } },
            else => |answer| .{ .no_engine = answer },
        };
    }

    /// What the player can do, the first being what the state asks for.
    pub fn actions(state: State) []const Action {
        return switch (state) {
            .ready => &.{ .play, .change_settings, .change_mods, .open_folder },
            .partial => &.{ .play, .complete, .change_settings, .change_mods, .open_folder },
            .incomplete => &.{ .resume_install, .delete, .open_folder, .remove },
            .not_found => |found| switch (found) {
                .no_folder, .nothing => &.{ .locate, .remove },
                .installed, .missing, .unreadable, .medium => &.{ .locate, .remove, .open_folder },
            },
            .not_writable => &.{ .copy, .play, .open_folder },
            .no_engine => &.{ .download_engine, .choose_engine, .open_folder },
            .no_version => &.{ .download_engine, .follow_updates, .choose_engine, .open_folder },
        };
    }

    pub fn allows(state: State, action: Action) bool {
        return std.mem.findScalar(Action, state.actions(), action) != null;
    }

    /// Whether something can be added to the game: the discs' part that it lacks, or another text.
    pub fn allowsCompletion(state: State) bool {
        return state == .ready or state == .partial;
    }

    /// Whether the player has something to do before the game can be played well.
    pub fn needsCare(state: State) bool {
        return state != .ready and state != .partial;
    }

    /// The state of an installation of `game` in a few words, for a list.
    pub fn label(state: State, arena: Allocator, game: *const contract.Game) Allocator.Error![]const u8 {
        return switch (state) {
            .partial => strings.fill(arena, strings.state_labels.partial, .{ .lacks = game.completion.?.lacks }),
            inline else => |_, which| @field(strings.state_labels, @tagName(which)),
        };
    }

    /// The state in words, for the player: why the installation is in it, and what to do.
    pub fn words(state: State, arena: Allocator, installation: Installation, engine: ?engines.Installed) Allocator.Error![]const u8 {
        const texts = strings.states;
        const game = installation.game;
        return switch (state) {
            .ready => texts.ready,
            .partial => |media| {
                var names: std.ArrayList([]const u8) = .empty;
                var places = media.iterator(.{});
                while (places.next()) |place| try names.append(arena, game.media[place].name);
                return strings.fill(arena, texts.partial, .{ .lacks = game.completion.?.lacks, .media = try std.mem.join(arena, ", ", names.items) });
            },
            .incomplete => strings.fill(arena, if (installation.isDeletable()) texts.incomplete else texts.incomplete_there, .{ .game = game.name }),
            .not_found => |found| switch (found) {
                .medium => strings.fill(arena, texts.disc_files, .{ .game = game.name }),
                // A file is there in place of the folder.
                .no_folder, .nothing => strings.fill(arena, texts.gone, .{ .game = game.name }),
                .missing => |file| strings.fill(arena, texts.missing, .{ .game = game.name, .file = file }),
                .installed => |inside| strings.fill(arena, texts.moved, .{ .game = game.name, .folder = inside }),
                .unreadable => |err| strings.fill(arena, texts.unreadable, .{ .game = game.name, .reason = strings.reason(err) }),
            },
            .not_writable => |err| strings.fill(arena, texts.not_writable, .{ .game = game.name, .reason = strings.reason(err) }),
            .no_version => |version| strings.fill(arena, texts.no_version, .{
                .engine = game.engine.name,
                .version = try std.fmt.allocPrint(arena, "{f}", .{version}),
            }),
            .no_engine => |answer| {
                const none = strings.fill(arena, texts.no_engine, .{ .engine = game.engine.name, .game = game.name });
                const program = (engine orelse return none).program;
                return switch (answer orelse return none) {
                    .version => none,
                    .too_old => |version| (Problem{ .engine_too_old = version }).words(arena, game),
                    .stranger => (Problem{ .not_engine = program }).words(arena, game),
                    .unstartable => |err| strings.fill(arena, texts.engine_unstartable, .{ .file = program, .reason = strings.reason(err), .engine = game.engine.name }),
                };
            },
        };
    }
};

/// What the player can do with an installation.
pub const Action = enum {
    play,
    /// Add what it lacks.
    complete,
    /// Change the game's own settings.
    change_settings,
    /// Install again over what is there.
    resume_install,
    /// Delete the files. Only for a folder the launcher made (`Installation.isDeletable`).
    delete,
    /// Choose which mods are on, and their order.
    change_mods,
    /// Say which folder the game is in now.
    locate,
    /// Copy the game into a folder that can be written to.
    copy,
    /// Download the latest engine, or the version the installation stays on.
    download_engine,
    /// End the stay on a version.
    follow_updates,
    choose_engine,
    /// Take the installation off the list. Its files stay.
    remove,
    open_folder,
};

const testing = std.testing;

const test_installation: Installation = .{ .id = "one", .game = &stand_in.game, .folder = "/games/one", .name = "One", .made = null, .engine = null };
const test_engine: engines.Installed = .{
    .id = "engine",
    .engine = &stand_in.engine,
    .kind = .external,
    .program = "/engine",
    .version = .{ .major = 1, .minor = 1, .patch = 0 },
};

fn expectState(expected: ?std.meta.Tag(State), condition: ?@FieldType(Installation, "condition"), incomplete: bool, engine: ?engines.Installed) !void {
    var installation = test_installation;
    installation.condition = condition orelse null;
    installation.incomplete = incomplete;
    const state = State.of(installation, engine);
    try testing.expectEqual(expected, if (state) |known| std.meta.activeTag(known) else null);
}

test "the state follows from the folder, the mark and the engine" {
    var usable = test_engine;
    usable.answer = .{ .version = usable.version };
    var gone = test_engine;
    gone.answer = .{ .unstartable = error.FileNotFound };

    try expectState(.ready, .writable, false, usable);
    try expectState(.no_engine, .writable, false, null);
    try expectState(.no_engine, .writable, false, gone);
    try expectState(.not_writable, .{ .read_only = error.AccessDenied }, false, usable);
    try expectState(.not_found, .{ .absent = .no_folder }, false, usable);
    try expectState(.not_found, .{ .absent = .{ .missing = "game.dat" } }, false, usable);
    // An install that stopped may have left a folder that looks whole, or one that doesn't.
    try expectState(.incomplete, .writable, true, usable);
    try expectState(.incomplete, .{ .absent = .{ .missing = "game.dat" } }, true, null);
    try expectState(.not_found, .{ .absent = .no_folder }, true, usable);
    // What wasn't looked at yet, unless what was is enough.
    try expectState(null, null, false, usable);
    try expectState(null, null, true, usable);
    try expectState(null, .writable, false, test_engine);
    try expectState(.not_found, .{ .absent = .no_folder }, false, test_engine);
}

test "a game that lacks what a disc holds can be played" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var usable = test_engine;
    usable.answer = .{ .version = usable.version };
    var installation = test_installation;
    installation.condition = .writable;
    installation.missing.set(1);
    const state = State.of(installation, usable).?;
    try testing.expect(state.allows(.play) and state.allows(.complete) and state.allows(.change_settings));
    try testing.expectEqualStrings("Without the films", try state.label(arena, installation.game));
    try testing.expectEqualStrings("Ready to play, without the films of Disc 2. You can add them.", try state.words(arena, installation, usable));
    // What stops the game comes first.
    try testing.expect(State.of(installation, null).? == .no_engine);
    installation.condition = .{ .read_only = error.AccessDenied };
    try testing.expect(State.of(installation, usable).? == .not_writable);
    installation.incomplete = true;
    try testing.expect(State.of(installation, usable).? == .incomplete);
}

test "an installation whose version is gone has no engine" {
    var installation = test_installation;
    installation.condition = .writable;
    installation.pinned = .{ .major = 1, .minor = 1, .patch = 0 };
    var installed = test_engine;
    installed.answer = .{ .unstartable = error.FileNotFound };
    for ([_]?engines.Installed{ null, installed }) |engine| {
        const state = State.of(installation, engine).?;
        try testing.expectFmt("1.1.0", "{f}", .{state.no_version});
        try testing.expectEqualStrings(try (State{ .no_engine = null }).label(testing.allocator, &stand_in.game), try state.label(testing.allocator, &stand_in.game));
    }
    installed.answer = .{ .version = installed.version };
    try testing.expectEqual(State.ready, State.of(installation, installed).?);
    // Getting it again wouldn't help.
    installed.answer = .{ .too_old = installed.version };
    try testing.expect(State.of(installation, installed).?.no_engine.? == .too_old);
}

test "each state offers what fits it" {
    for ([_]struct { State, []const Action }{
        .{ .ready, &.{ .play, .change_settings, .change_mods, .open_folder } },
        .{ .incomplete, &.{ .resume_install, .delete, .open_folder, .remove } },
        .{ .{ .not_found = .no_folder }, &.{ .locate, .remove } },
        .{ .{ .not_writable = error.AccessDenied }, &.{ .copy, .play, .open_folder } },
        .{ .{ .no_engine = null }, &.{ .download_engine, .choose_engine, .open_folder } },
        .{ .{ .no_version = test_engine.version }, &.{ .download_engine, .follow_updates, .choose_engine, .open_folder } },
    }) |example| try testing.expectEqualSlices(Action, example[1], example[0].actions());
}

test "a state says why, and what to do" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    for ([_]struct { State, []const u8 }{
        .{ .{ .not_found = .{ .missing = "game.dat" } }, "The folder doesn't hold Stand-in Game any more: game.dat is missing. Find where the game is now, or remove it from the list." },
        .{ .{ .not_writable = error.ReadOnlyFileSystem }, "Stand-in Game can't keep its settings and your progress in its folder: the disk is read-only. Copy it to a folder of yours." },
        .{ .{ .no_engine = null }, "Download Stand-in Engine, or choose a copy or an archive of it already on this computer, to play Stand-in Game." },
        .{ .{ .no_version = test_engine.version }, "This installation stays on Stand-in Engine 1.1.0, which isn't on this computer. Get it back, or follow updates again." },
        .{ .{ .no_engine = .{ .unstartable = error.FileNotFound } }, "/engine can't be started: it isn't there. Choose Stand-in Engine again." },
        .{ .{ .no_engine = .{ .too_old = .{ .major = 1, .minor = 0, .patch = 2 } } }, "Stand-in Engine 1.0.2 is too old for this launcher. Get version 1.1.0-rc.3 or later." },
    }) |example| try testing.expectEqualStrings(example[1], try example[0].words(arena, test_installation, test_engine));
}
