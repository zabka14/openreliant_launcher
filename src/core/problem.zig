//! What went wrong, for a screen to show: what happened, why, and what the player can do.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Refusal = @import("delete.zig").Refusal;
const engines = @import("engines.zig");
const mod_change = @import("mod_change.zig");
const Game = @import("game.zig").Game;
const Failure = @import("install.zig").Failure;
const releases = @import("releases.zig");
const stand_in = @import("stand_in.zig");
const store = @import("store.zig");
const strings = @import("strings.zig");

pub const Problem = union(enum) {
    /// The folder doesn't hold the game: `file` is the first missing.
    file_missing: struct { folder: []const u8, file: []const u8 },
    no_folder: []const u8,
    /// The folder holds the files of a medium, not the installed game.
    disc_files: struct { folder: []const u8, medium: []const u8 },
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
    /// The game's settings file, called `file`, can't be read or written.
    game_settings_unread: struct { file: []const u8, err: anyerror },
    game_settings_not_kept: struct { file: []const u8, err: anyerror },
    /// The folder is that of another installation.
    already_listed: []const u8,
    /// The disk that holds `folder` lacks room for a copy: both in bytes.
    no_room: struct { folder: []const u8, needed: u64, free: u64 },
    /// The game wasn't copied, because of this file or folder.
    copy_failed: struct { path: []const u8, err: anyerror },
    /// The folder of a copy that stopped couldn't be removed.
    copy_left: []const u8,
    /// This folder holds files of the game that couldn't be put back in the game's folder.
    files_held: []const u8,
    /// The folder wasn't deleted, since it isn't one to delete.
    delete_refused: struct { folder: []const u8, why: Refusal },
    /// The folder wasn't deleted, or not whole when `touched`, because of this file or folder in it.
    delete_failed: struct { folder: []const u8, path: []const u8, err: anyerror, touched: bool },
    /// Nothing was deleted, since the settings can't tell that it started.
    delete_unkept: anyerror,
    /// The player gave several files or folders as one mod.
    one_mod_at_a_time,
    /// What the player gave, called `file`, isn't added to the mods.
    mod_refused: struct { file: []const u8, why: mod_change.Refusal },
    /// This mod of a repository wasn't downloaded.
    mod_not_fetched: struct { name: []const u8, err: anyerror },
    /// `file` wasn't added, or the mod `name` removed, because of this error, for the first with this
    /// file or folder.
    mod_not_added: struct { file: []const u8, path: []const u8, err: anyerror },
    mod_not_removed: struct { name: []const u8, err: anyerror },
    /// The mod was added, and the game leaves out the folders in it.
    mod_has_folders: []const u8,
    /// What this is couldn't be deleted after a mod was added or removed.
    mod_left: []const u8,
    /// These archives of the player's own have a newer version, and weren't updated with the others.
    mods_left_out: []const u8,
    install_failed: Failure,
    /// Nothing was added to an installed game.
    completion_failed: Failure,
    /// The game was installed without the translation.
    translation_refused: Failure,
    /// Nothing was added to the game in `folder`: its disk lacks room, both in bytes.
    no_room_to_add: struct { folder: []const u8, needed: u64, free: u64 },
    /// Or its folder changed since. Null when the game isn't in it any more.
    no_folder_to_add: struct { folder: []const u8, err: ?anyerror },
    /// Nothing was installed, since the settings can't tell that it started.
    install_unkept: anyerror,
    /// The system opened no program for this file or page, for this reason of its own.
    not_opened: struct { what: []const u8, why: []const u8 },
    /// The system's dialog didn't open, for this reason of its own.
    no_dialog: []const u8,
    no_thread: anyerror,
    /// The engine couldn't be fetched.
    download_failed: anyerror,
    /// The engine has no release out.
    no_release,
    /// This version of the engine, which was asked for, isn't among its releases.
    release_gone: engines.Version,
    /// The latest release of the engine is this one, which the launcher can't drive.
    release_too_old: engines.Version,
    /// The release is out, and its files aren't all there yet.
    release_unready: engines.Version,
    /// This archive isn't the one the release's checksums are for.
    digest_wrong: []const u8,
    /// This version of the engine stays in the store.
    version_not_removed: struct { version: engines.Version, err: anyerror },
    /// The version was taken off the list alone: its program isn't in the store.
    version_elsewhere: []const u8,
    /// The version stays, since its folder holds this file or folder, which isn't the engine's.
    version_holds: struct { version: engines.Version, path: []const u8 },
    /// The store didn't take the archive `file`. The launcher needs the one for `needed`.
    archive_refused: struct { file: []const u8, why: store.Refusal, needed: releases.Target },
    /// The archive `file` couldn't be read, or its engine written to the store.
    import_failed: struct { file: []const u8, err: anyerror },
    /// The archive `file` was added, and isn't the official one of its version.
    archive_unofficial: struct { file: []const u8, version: engines.Version },
    /// The archive `file` was added, and couldn't be compared with the official one of its version, for
    /// this reason. Null when the release has no checksum for it.
    archive_uncompared: struct { file: []const u8, version: engines.Version, err: ?anyerror },

    /// The problem in words, for the player of `game`.
    pub fn words(problem: Problem, arena: Allocator, game: *const Game) Allocator.Error![]const u8 {
        const texts = strings.problems;
        const engine = game.engine;
        return switch (problem) {
            .file_missing => |what| strings.fill(arena, texts.file_missing, .{ .folder = what.folder, .game = game.name, .file = what.file }),
            .no_folder => |folder| strings.fill(arena, texts.no_folder, .{ .folder = folder, .game = game.name }),
            .disc_files => |what| strings.fill(arena, texts.disc_files, .{ .folder = what.folder, .game = game.name, .medium = what.medium }),
            .folder_unreadable => |what| strings.fill(arena, texts.folder_unreadable, .{ .folder = what.folder, .reason = strings.reason(what.err) }),
            .not_engine => |program| strings.fill(arena, texts.not_engine, .{ .file = std.fs.path.basename(program), .engine = engine.name, .program = engine.program }),
            .engine_too_old => |version| tooOld(arena, texts.engine_too_old, engine, version),
            .engine_unstartable => |what| strings.fill(arena, texts.engine_unstartable, .{ .file = std.fs.path.basename(what.program), .reason = strings.reason(what.err) }),
            .game_unstartable => |what| strings.fill(arena, texts.game_unstartable, .{ .game = game.name, .file = what.program, .engine = engine.name, .reason = strings.reason(what.err) }),
            .game_failed => |why| if (why) |given|
                strings.fill(arena, texts.game_failed_why, .{ .game = game.name, .reason = given })
            else
                strings.fill(arena, texts.game_failed, .{ .game = game.name }),
            .not_kept => |err| strings.fill(arena, texts.not_kept, .{ .reason = strings.reason(err) }),
            .game_settings_unread => |what| strings.fill(arena, texts.game_settings_unread, .{ .file = what.file, .reason = strings.reason(what.err) }),
            .game_settings_not_kept => |what| strings.fill(arena, texts.game_settings_not_kept, .{ .file = what.file, .reason = strings.reason(what.err) }),
            .already_listed => |folder| strings.fill(arena, texts.already_listed, .{ .folder = folder }),
            .no_room => |what| strings.fill(arena, texts.no_room, .{
                .folder = what.folder,
                .needed = try strings.size(arena, what.needed),
                .free = try strings.size(arena, what.free),
            }),
            .copy_failed => |what| strings.fill(arena, texts.copy_failed, .{ .game = game.name, .path = what.path, .reason = strings.reason(what.err) }),
            .files_held => |folder| strings.fill(arena, texts.files_held, .{ .game = game.name, .folder = folder }),
            .copy_left => |folder| strings.fill(arena, texts.copy_left, .{ .game = game.name, .folder = folder }),
            .delete_refused => |what| strings.fill(arena, texts.delete_refused, .{ .folder = what.folder, .reason = try refusal(arena, game, what.why) }),
            .delete_failed => |what| strings.fill(arena, if (what.touched) texts.delete_stopped else texts.delete_failed, .{ .folder = what.folder, .path = what.path, .reason = strings.reason(what.err) }),
            .delete_unkept => |err| strings.fill(arena, texts.delete_unkept, .{ .reason = strings.reason(err) }),
            .one_mod_at_a_time => texts.one_mod_at_a_time,
            .mod_refused => |what| modWords(arena, game, what.file, what.why),
            .mod_not_fetched => |what| strings.fill(arena, texts.mod_not_fetched, .{ .name = what.name, .reason = strings.repositoryReason(what.err) }),
            .mod_not_added => |what| strings.fill(arena, texts.mod_not_added, .{ .file = what.file, .path = what.path, .reason = strings.modReason(what.err) }),
            .mod_not_removed => |what| strings.fill(arena, texts.mod_not_removed, .{ .name = what.name, .reason = strings.modReason(what.err) }),
            .mod_has_folders => |name| strings.fill(arena, texts.mod_has_folders, .{ .name = name, .game = game.name }),
            .mod_left => |path| strings.fill(arena, texts.mod_left, .{ .path = path }),
            .mods_left_out => |names| strings.fill(arena, texts.mods_left_out, .{ .names = names }),
            .install_failed => |failure| installWords(arena, game, failure.why),
            .completion_failed => |failure| switch (failure.why) {
                .unwritable => |err| strings.fill(arena, strings.install_problems.unwritable_added, .{ .reason = strings.reason(err) }),
                .full => strings.install_problems.full_added,
                else => |why| installWords(arena, game, why),
            },
            .translation_refused => |failure| strings.fill(arena, strings.installing.without_translation, .{ .reason = try installWords(arena, game, failure.why) }),
            .no_room_to_add => |what| strings.fill(arena, texts.no_room_to_add, .{
                .folder = what.folder,
                .needed = try strings.size(arena, what.needed),
                .free = try strings.size(arena, what.free),
            }),
            .no_folder_to_add => |what| if (what.err) |err|
                strings.fill(arena, texts.no_folder_to_add, .{ .folder = what.folder, .reason = strings.reason(err) })
            else
                strings.fill(arena, texts.no_game_to_add, .{ .folder = what.folder, .game = game.name }),
            .install_unkept => |err| strings.fill(arena, texts.install_unkept, .{ .reason = strings.reason(err) }),
            .not_opened => |what| strings.fill(arena, texts.not_opened, .{ .what = what.what, .reason = what.why }),
            .no_dialog => |why| strings.fill(arena, texts.no_dialog, .{ .reason = why }),
            .no_thread => |err| strings.fill(arena, texts.no_thread, .{ .reason = strings.reason(err) }),
            .download_failed => |err| strings.fill(arena, texts.download_failed, .{ .engine = engine.name, .reason = strings.reason(err) }),
            .no_release => strings.fill(arena, texts.no_release, .{ .engine = engine.name }),
            .release_gone => |version| strings.fill(arena, texts.release_gone, .{ .engine = engine.name, .version = try print(arena, version) }),
            .release_too_old => |version| tooOld(arena, texts.release_too_old, engine, version),
            .release_unready => |version| strings.fill(arena, texts.release_unready, .{ .engine = engine.name, .version = try print(arena, version) }),
            .digest_wrong => |file| strings.fill(arena, texts.digest_wrong, .{ .file = file }),
            .version_not_removed => |what| strings.fill(arena, texts.version_not_removed, .{ .engine = engine.name, .version = try print(arena, what.version), .reason = strings.reason(what.err) }),
            .version_holds => |what| strings.fill(arena, texts.version_holds, .{ .engine = engine.name, .version = try print(arena, what.version), .path = what.path }),
            .version_elsewhere => |program| strings.fill(arena, texts.version_elsewhere, .{ .file = program }),
            .import_failed => |what| strings.fill(arena, texts.import_failed, .{ .file = what.file, .reason = strings.reason(what.err) }),
            .archive_unofficial => |what| strings.fill(arena, texts.archive_unofficial, .{ .file = what.file, .engine = engine.name, .version = try print(arena, what.version) }),
            .archive_uncompared => |what| if (what.err) |err|
                strings.fill(arena, texts.archive_uncompared, .{ .file = what.file, .engine = engine.name, .version = try print(arena, what.version), .reason = strings.reason(err) })
            else
                strings.fill(arena, texts.archive_unlisted, .{ .file = what.file, .engine = engine.name, .version = try print(arena, what.version) }),
            .archive_refused => |what| switch (what.why) {
                .not_engine => strings.fill(arena, texts.archive_not_engine, .{ .file = what.file, .engine = engine.name }),
                .damaged => strings.fill(arena, texts.archive_damaged, .{ .file = what.file }),
                .other_target => |target| strings.fill(arena, texts.archive_other_target, .{
                    .file = what.file,
                    .target = try print(arena, target),
                    .needed = try print(arena, what.needed),
                }),
                .too_old => |version| tooOld(arena, texts.engine_too_old, engine, version),
                .unstartable => |err| strings.fill(arena, texts.engine_unstartable, .{ .file = engine.name, .reason = strings.reason(err) }),
                .holds => |path| strings.fill(arena, texts.archive_holds, .{ .engine = engine.name, .path = path }),
            },
        };
    }

    /// The title of the screen that tells the problem, when it stops the player: something they asked for
    /// or need ended without being done, and the screen they are on doesn't help. Null for the others,
    /// such as a folder that isn't the game's: the player is where another one is picked. `has_engine`
    /// tells whether the game can be played without what was being downloaded.
    pub fn title(problem: Problem, arena: Allocator, game: *const Game, has_engine: bool) Allocator.Error!?[]const u8 {
        const texts = strings.problem.titles;
        return try strings.fill(arena, switch (problem) {
            .download_failed, .no_release, .release_gone, .release_too_old, .release_unready, .digest_wrong => if (has_engine) return null else texts.engine,
            .install_failed, .install_unkept => texts.install,
            .completion_failed => texts.complete,
            .game_failed => texts.crash,
            .game_unstartable => texts.start,
            .copy_failed, .no_room => texts.copy,
            .delete_failed => texts.delete,
            .file_missing,
            .no_folder,
            .disc_files,
            .folder_unreadable,
            .not_engine,
            .engine_too_old,
            .engine_unstartable,
            .not_kept,
            .game_settings_unread,
            .game_settings_not_kept,
            .already_listed,
            .copy_left,
            .files_held,
            .delete_refused,
            .delete_unkept,
            .not_opened,
            .no_dialog,
            .no_thread,
            .version_not_removed,
            .version_elsewhere,
            .version_holds,
            // The game can be played, and the screen of the install says so.
            .translation_refused,
            .no_room_to_add,
            .no_folder_to_add,
            .one_mod_at_a_time,
            .mod_refused,
            .mod_not_fetched,
            .mod_not_added,
            .mod_not_removed,
            .mod_has_folders,
            .mod_left,
            .mods_left_out,
            .archive_refused,
            .import_failed,
            // The engine was added, and can be played.
            .archive_unofficial,
            .archive_uncompared,
            => return null,
        }, .{ .game = game.name, .engine = game.engine.name });
    }

    fn refusal(arena: Allocator, game: *const Game, why: Refusal) Allocator.Error![]const u8 {
        const texts = strings.refusals;
        return switch (why) {
            .not_made => texts.not_made,
            .another => texts.another,
            .root => texts.root,
            .link => texts.link,
            .keeps => |place| strings.fill(arena, texts.keeps, .{ .place = place }),
            .gone => texts.gone,
            .other => strings.fill(arena, texts.other, .{ .game = game.name }),
            .unreadable, .holds_game => |err| strings.fill(arena, texts.unreadable, .{ .reason = strings.reason(err) }),
        };
    }

    fn modWords(arena: Allocator, game: *const Game, file: []const u8, why: mod_change.Refusal) Allocator.Error![]const u8 {
        const texts = strings.mod_refusals;
        return switch (why) {
            .no_mod => strings.fill(arena, texts.no_mod, .{ .file = file, .extension = game.mods.?.archive_extension }),
            .several => |names| strings.fill(arena, texts.several, .{ .file = file, .names = names }),
            .holds_mods => strings.fill(arena, texts.holds_mods, .{ .file = file, .game = game.name }),
            .unreadable => |err| strings.fill(arena, texts.unreadable, .{ .file = file, .game = game.name, .reason = strings.modReason(err) }),
            .checksum_differs => strings.fill(arena, texts.checksum_differs, .{ .file = file }),
            .zip_damaged => strings.fill(arena, texts.zip_damaged, .{ .file = file }),
            .zip_unsafe => strings.fill(arena, texts.zip_unsafe, .{ .file = file }),
            .zip_too_large => strings.fill(arena, texts.zip_too_large, .{ .file = file }),
            .bad_name => |name| strings.fill(arena, texts.bad_name, .{ .name = name, .game = game.name }),
            .twin => |name| strings.fill(arena, texts.twin, .{ .file = file, .name = name, .game = game.name }),
            .by_hand => |name| strings.fill(arena, texts.by_hand, .{ .file = file, .name = name }),
            .digest_differs => strings.fill(arena, texts.digest_differs, .{ .file = file }),
            .no_room => |room| strings.fill(arena, texts.no_room, .{ .file = file, .needed = try strings.size(arena, room.needed), .free = try strings.size(arena, room.free) }),
        };
    }

    fn installWords(arena: Allocator, game: *const Game, why: Failure.Why) Allocator.Error![]const u8 {
        const texts = strings.install_problems;
        return switch (why) {
            .gone => |path| strings.fill(arena, texts.gone, .{ .path = path }),
            .not_image => |path| strings.fill(arena, texts.not_image, .{ .path = path }),
            .other_disc => |path| strings.fill(arena, texts.other_disc, .{ .path = path, .game = game.name }),
            .twice => |medium| strings.fill(arena, texts.twice, .{ .medium = game.media[medium].name }),
            .needs => |medium| strings.fill(arena, texts.needs, .{ .medium = game.media[medium].name, .game = game.name }),
            .not_translation => |path| strings.fill(arena, texts.not_translation, .{ .path = path, .engine = game.engine.name }),
            .translation_lacks => |what| strings.fill(arena, texts.translation_lacks, .{ .path = what.path, .file = what.file }),
            .translation_damaged => |path| strings.fill(arena, texts.translation_damaged, .{ .path = path }),
            .translation_unreadable => |what| strings.fill(arena, texts.translation_unreadable, .{ .path = what.path, .reason = strings.reason(what.err) }),
            .unknown_release => strings.fill(arena, texts.unknown_release, .{ .engine = game.engine.name }),
            .damaged => |what| {
                const medium = if (what.medium) |index| game.media[index].name else texts.a_disc;
                return if (what.after) |file|
                    strings.fill(arena, texts.damaged_after, .{ .medium = medium, .file = file })
                else
                    strings.fill(arena, texts.damaged, .{ .medium = medium });
            },
            .lacks => |what| strings.fill(arena, texts.lacks, .{
                .medium = if (what.medium) |index| game.media[index].name else texts.a_disc,
                .file = what.file,
            }),
            .unwritable => |err| strings.fill(arena, texts.unwritable, .{ .game = game.name, .reason = strings.reason(err) }),
            .busy => texts.busy,
            .full => texts.full,
            .unstartable => |err| strings.fill(arena, texts.unstartable, .{ .engine = game.engine.name, .reason = strings.reason(err) }),
            .other => strings.fill(arena, texts.other, .{ .engine = game.engine.name }),
        };
    }

    fn tooOld(arena: Allocator, text: []const u8, engine: *const engines.Engine, version: engines.Version) Allocator.Error![]const u8 {
        return strings.fill(arena, text, .{ .engine = engine.name, .version = try print(arena, version), .minimum = try print(arena, engine.minimum) });
    }

    fn print(arena: Allocator, value: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(arena, "{f}", .{value});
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
    const none: Problem = .{ .release_too_old = try .parse("1.0.2") };
    try std.testing.expectEqualStrings(
        "No release of Stand-in Engine recent enough is out yet: the latest is 1.0.2, and this launcher needs 1.1.0-rc.3 or later. Choose the archive of a later one if you have it, or open the launcher again once it is out.",
        try none.words(arena, &stand_in.game),
    );
    const offline: Problem = .{ .download_failed = error.NoNetwork };
    try std.testing.expectEqualStrings(
        "Stand-in Engine can't be downloaded: there is no connection to the server. Try again, or choose a copy of Stand-in Engine already on this computer.",
        try offline.words(arena, &stand_in.game),
    );
    const kept: Problem = .{ .delete_refused = .{ .folder = "/games", .why = .{ .keeps = "/games/one" } } };
    try std.testing.expectEqualStrings(
        "/games wasn't deleted, because it holds /games/one, which has to stay. You can still remove it from the list, which leaves its files alone.",
        try kept.words(arena, &stand_in.game),
    );
    const cut: Problem = .{ .install_failed = .{ .why = .{ .damaged = .{ .medium = 1, .after = "game.dat" } }, .said = "EndOfImage" } };
    try std.testing.expectEqualStrings(
        "Disc 2 can't be read to its end: the install stopped after game.dat. Its image is damaged or incomplete. Copy it or make it again.",
        try cut.words(arena, &stand_in.game),
    );
    const added: Problem = .{ .completion_failed = .{ .why = .{ .unwritable = error.AccessDenied } } };
    try std.testing.expectEqualStrings(
        "The game's folder can't be written, so nothing was added: access is denied. Close the programs that use it, and try again.",
        try added.words(arena, &stand_in.game),
    );
    const twin: Problem = .{ .mod_refused = .{ .file = "viper.zip", .why = .{ .twin = "viper.pak" } } };
    try std.testing.expectEqualStrings(
        "viper.pak is already among the mods, and Stand-in Game would load both. Remove viper.pak, then add viper.zip again.",
        try twin.words(arena, &stand_in.game),
    );
    const other: Problem = .{ .archive_refused = .{
        .file = "engine-v1.1.0-linux-aarch64.tar.gz",
        .why = .{ .other_target = .{ .os = .linux, .arch = .aarch64 } },
        .needed = .{ .os = .windows, .arch = .x86_64 },
    } };
    try std.testing.expectEqualStrings(
        "engine-v1.1.0-linux-aarch64.tar.gz is for linux-aarch64. This computer needs the one for windows-x86_64.",
        try other.words(arena, &stand_in.game),
    );
}
