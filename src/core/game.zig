//! What the launcher asks of a game. The rest of the launcher knows this contract alone, and never
//! names a game, its discs or its files: `src/games/` holds one description for each game, and the
//! list of games.
//!
//! The contract is written as a protocol: plain values one way, events the other (`job.zig`), so
//! that a description can drive another program, read files, or be a stand-in for the tests. It
//! grows with what the launcher does: each part of it (the media, the options, the engine, looking
//! at a path, installing, the arguments to play with, and the mods, settings and look that a game
//! may not have) comes with the first screen that needs it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const Engine = @import("engines.zig").Engine;
const installs = @import("install.zig");
const Listing = @import("listing.zig").Description;
const Look = @import("look.zig").Description;
const Mods = @import("mods.zig").Description;
const launch_options = @import("launch_options.zig");
const Option = @import("options.zig").Option;
const SettingsFile = @import("game_settings.zig").Description;

/// Some of a game's media, each by its place in the game's `media`.
pub const MediaSet = std.bit_set.Integer(8);

pub const Game = struct {
    /// What the launcher's settings call the game. It never changes, and is made of small letters,
    /// digits and hyphens, so that it can also name a section or a folder.
    id: []const u8,
    /// The game's name, as the player reads it.
    name: []const u8,
    /// The program that plays the game. Several games may share one.
    engine: *const Engine,
    /// What the game is installed from, in the order the player is asked for it.
    media: []const Medium,
    /// The usual extensions of an image of a medium, and of a file that describes one, as
    /// `Pick.Filter` takes them: a help to find the file, since `inspect` goes by what the file holds.
    images: []const u8,
    /// Says what the file or the folder `path` is, without changing anything in it. `engine` is the
    /// engine's program, whose tools read disc images: without it, only folders are known. What it
    /// returns is in `arena`.
    inspect: *const fn (arena: Allocator, io: Io, path: []const u8, engine: ?[]const u8) InspectError!Inspection,
    /// What the player can ask of an install beyond its default way.
    options: []const Option = &.{},
    /// The name of the folder the launcher proposes to install the game in.
    folder: []const u8,
    /// About how many bytes an install from these media writes in the game's folder.
    room: *const fn (request: Request) u64,
    /// Installs the game, and tells `run` what it does as it goes. It returns `done` only once it has
    /// checked that the folder holds what was asked for. When the job is cancelled it stops whatever
    /// it started, and passes `error.Canceled` on.
    install: *const fn (run: *installs.Run, order: Order) InspectError!installs.Outcome,
    /// What can be added to the game once it is installed, for a game that allows it.
    completion: ?Completion = null,
    /// What the engine is given to play the game installed in `folder` with `chosen`, which are
    /// options of the game's own that its `refuse` took.
    arguments: *const fn (arena: Allocator, folder: []const u8, chosen: []const launch_options.Chosen) Allocator.Error![]const []const u8,
    /// What the player can start the game with. Those that last as long come together.
    launch_options: []const *const launch_options.Option = &.{},
    /// What the engine can list for the player.
    listings: []const Listing = &.{},
    /// The game's settings the player can change here, for a game that keeps them in a file the
    /// launcher can write.
    settings: ?SettingsFile = null,
    /// How the game keeps its mods, for a game that has some. The file of its settings then says
    /// which are on, so it needs `settings` too.
    mods: ?*const Mods = null,
    /// Where the game's disc has the look of its original installer, for a game whose disc has one.
    look: ?*const Look = null,
};

pub const InspectError = Allocator.Error || Io.Cancelable;

/// One of the discs, or of whatever else the game comes on.
pub const Medium = struct {
    /// As the player reads it on the medium, such as "Disc 1".
    name: []const u8,

    /// A medium that `inspect` recognised.
    pub const Found = struct {
        /// Its place in the game's `media`.
        medium: usize,
        edition: Edition,
    };
};

/// How an installed game gets what its install left out.
pub const Completion = struct {
    /// What an installation lacks when it was made without one of the media, to follow "without". The
    /// game can be played all the same.
    lacks: []const u8,
    /// The medium that the game's own text is on, by its place in `media`.
    text_medium: usize,
    /// The media whose part isn't in the folder of the installed game, or isn't whole.
    missing: *const fn (io: Io, folder: []const u8) Io.Cancelable!MediaSet,
    /// Adds what the request asks for to the game installed in the order's folder, and tells `run` as
    /// `Game.install` does. Whatever stops it, the game can still be played: a file is replaced only by
    /// a whole one.
    run: *const fn (run: *installs.Run, order: Order) InspectError!installs.Outcome,
};

/// The game as it was sold in some countries.
pub const Release = struct {
    /// As the player reads it, such as "French release".
    name: []const u8,
    /// Whether one medium holds the whole game, so that no other is needed.
    one_medium: bool = false,
};

/// What a medium tells of its release.
pub const Edition = union(enum) {
    known: *const Release,
    /// The medium is one that differs between releases, and this one isn't known: the file that
    /// tells them apart, and its size in bytes.
    unknown: struct { file: []const u8, size: u64 },
    /// The medium is one that doesn't tell.
    untold,
};

/// What to install the game from, and what else the install is asked for.
pub const Request = struct {
    /// Recognised media, in the order of the game's `media`. Without those that the release doesn't
    /// need, and those the player leaves out.
    sources: []const Source,
    /// Null for one the launcher doesn't know, which the player asked to install from all the same.
    release: ?*const Release,
    /// Whether the media are changed in a drive during the install: once those in `sources` are
    /// installed and free to be taken out, it asks for the others that the release needs.
    asks: bool = false,
    /// The media that an install which stopped had copied whole, and that aren't in `sources`: the player
    /// doesn't have to give them again.
    copied: MediaSet = .empty,
    /// A translation to put over the game's text: the folder that holds its files, or the program that
    /// installs it. The program is read, and never run.
    translation: ?[]const u8 = null,
    /// Whether an installed game gets its own text back, in place of a translation. The medium that has
    /// it is in `sources`.
    original_text: bool = false,

    pub const Source = struct {
        /// Its place in the game's `media`.
        medium: usize,
        /// The image, or the folder that holds the medium's files.
        path: []const u8,
    };

    /// Whether one medium holds the whole game.
    pub fn isOneMedium(request: Request) bool {
        return if (request.release) |release| release.one_medium else false;
    }
};

/// What `Game.install` is given.
pub const Order = struct {
    request: Request,
    /// The engine's program.
    engine: []const u8,
    /// The folder to install in: a full path. It is there, and can be written to. It may hold what an
    /// install that stopped left.
    folder: []const u8,
    /// The media that such an install had copied whole, from the same paths where they are given again, by
    /// their places in the game's `media`. The game makes sure of it before it leaves one out.
    whole: []const usize = &.{},
    /// Whether an install that stopped was in the folder, so that a file of the game there may be cut
    /// short.
    unfinished: bool = false,
};

/// What a file or a folder is.
pub const Inspection = union(enum) {
    /// An image of a medium, or a folder that holds a medium's files.
    medium: Medium.Found,
    /// The game is installed in this folder: the one looked at, or one inside it.
    installed: []const u8,
    /// The first of the game's files that the folder lacks.
    missing: []const u8,
    /// There is nothing at the path.
    no_folder,
    unreadable: anyerror,
    /// It is a file, and not one to install the game from.
    nothing: Nothing,
};

/// Why a file isn't one to install the game from.
pub const Nothing = union(enum) {
    /// The launcher can't tell without the engine.
    no_engine,
    /// The engine's program that reads disc images can't be run.
    no_tool: struct { program: []const u8, err: anyerror },
    /// It isn't a disc image.
    not_image,
    /// It only describes a disc, whose data is in another file.
    description: Description,
    /// It is an image of a disc of something else.
    other_disc,
    /// It is a disc image that can't be read, for this reason in the tool's words.
    damaged: []const u8,
};

/// Where the data is that a file describes. `inspect` looks no further than the names of the files.
pub const Description = union(enum) {
    /// In this file, which is there.
    image: []const u8,
    /// In the file of this name, as the player reads it, which isn't beside the description.
    missing: []const u8,
    /// The description doesn't lead to an image that can be read.
    none,
};

/// Whether `id` can be a game's `id`.
pub fn isId(id: []const u8) bool {
    if (id.len == 0) return false;
    for (id) |character| switch (character) {
        'a'...'z', '0'...'9', '-' => {},
        else => return false,
    };
    return true;
}

test isId {
    try std.testing.expect(isId("test-game-2"));
    try std.testing.expect(!isId(""));
    try std.testing.expect(!isId("Test Game"));
}
