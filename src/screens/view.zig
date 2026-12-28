//! What a screen is given to draw a frame, and how it asks for something. A screen knows the core
//! and the interface alone: what it shows comes from here, and what it wants done, such as opening
//! another screen or starting the game, it asks for here, and the program does it (`src/app.zig`).

const std = @import("std");

const Completion = @import("../core/completion.zig").Completion;
const Version = @import("../core/engines.zig").Version;
const Value = @import("../core/field.zig").Value;
const Setting = @import("../core/game_settings.zig").Setting;
const Launcher = @import("../core/launcher.zig").Launcher;
const Preferences = @import("../core/preferences.zig").Preferences;
const Listing = @import("../core/listing.zig").Description;
const LaunchOption = @import("../core/launch_options.zig").Option;
const RepositoryEdit = @import("../core/repository_list.zig").Edit;
const sheets = @import("../core/sheet.zig");
const catalogue_row = @import("../ui/catalogue_row.zig");
const gui = @import("../ui/gui.zig");
const strings = @import("../core/strings.zig");
const pin = @import("pin.zig");
const Screen = @import("screens.zig").Screen;

pub const View = struct {
    /// What the launcher knows, to show: the game, its installation, its engine, what runs.
    launcher: *const Launcher,
    /// The launcher's own version.
    version: []const u8,
    /// Set by a screen to open another once the frame is drawn.
    go: ?Screen = null,
    /// Set to start the game.
    play: bool = false,
    /// What this machine can do, for the game's settings.
    machine: sheets.Machine = .{},
    /// Set to change the game's settings.
    set: ?sheets.Sheet.Wish = null,
    /// Set to change one of the launcher's own settings.
    set_preference: ?struct { name: Preferences.Name, value: Value } = null,
    /// Set to start the game that is about to start by itself without waiting any longer.
    start_now: bool = false,
    /// Set to stop it from starting by itself.
    cancel_start: bool = false,
    /// Set to have GitHub asked for a newer launcher.
    look_for_launcher: bool = false,
    /// Set to change what the installation shown is started with, to a value the option takes.
    set_launch_option: ?struct { option: *const LaunchOption, value: Value } = null,
    /// Set to have the engine list something, and to stop showing it.
    list: ?*const Listing = null,
    close_listing: bool = false,
    /// Set to download the engine.
    download: bool = false,
    /// Set to install the newer engine that `Launcher.offer` gives, when `Launcher.canUpdate`.
    update_engine: bool = false,
    /// Set to have GitHub asked for a newer engine.
    look_for_updates: bool = false,
    /// Set to play with the engine that has this id.
    use_engine: ?[]const u8 = null,
    /// Set to have the launcher look after the engine of the installation shown, which then follows
    /// updates.
    manage_engine: bool = false,
    /// Set to have the installation shown stay on this version of the engine.
    stay_on: ?Version = null,
    /// Set to choose the version that the next install uses and stays on, or none.
    install_with: ?pin.Choice = null,
    /// Set to play with the version before the one in use.
    go_back: bool = false,
    /// Set to remove an engine.
    remove_engine: ?RemoveEngine = null,
    /// Set to stop the download.
    cancel_download: bool = false,
    /// Set to stop looking at what the player picked, or adding the archive that it is.
    cancel_check: bool = false,
    /// Keep the version of the engine that is being removed, if it is still there.
    cancel_removal: bool = false,
    /// Set to open the system's dialog. `App.picked` takes what the player chose there.
    pick: ?Pick = null,
    /// What the player dropped on the window during this frame, and where: in ImGui's pixels.
    drop: ?Drop = null,
    /// Set to the place of the medium whose field took the drop. What is dropped with a first file is
    /// for the fields that follow.
    drop_disc: ?usize = null,
    /// The same, for the discs to add to the installation shown.
    drop_added: ?usize = null,
    /// Set to say what becomes of the text of the installation shown, when something is added to it.
    set_text: ?Completion.Text = null,
    /// Set to forget the translation given to add.
    clear_translation: bool = false,
    /// Set to add what the player gave to the installation shown.
    complete: bool = false,
    /// Set to the place of the medium whose field to empty.
    clear_disc: ?usize = null,
    /// Set to the place, among what the drives hold, of the disc to install from.
    take_drive: ?usize = null,
    /// Set to go on with the install without the medium it waits for.
    install_without: bool = false,
    /// Set to add the installed game that was given for this medium.
    add_from_disc: ?usize = null,
    /// Set to change the option at this place in the game's install options.
    set_option: ?struct { index: usize, value: Value } = null,
    /// With `go` to the install screen: what the player said they have.
    source: Source = .any,
    /// Set to install the game from the discs given.
    install: bool = false,
    /// Set to give up an install that waits for the engine.
    stop_waiting: bool = false,
    /// Set once the player has read the problem that stops them.
    dismiss: bool = false,
    /// Set to stop the install that runs.
    cancel_install: bool = false,
    /// Set to make the shortcut on the desktop, or to take it away.
    set_shortcut: ?bool = null,
    /// Set to take up the install of the installation `id`. With `starts`, it starts by itself when
    /// nothing is missing.
    resume_install: ?struct { id: []const u8, starts: bool } = null,
    /// Set to add the game that the folder to install in holds already.
    add_from_destination: bool = false,
    /// Set to the id of another installation, to show that one.
    select: ?[]const u8 = null,
    /// Set to give the installation shown another name.
    rename: ?[]const u8 = null,
    /// Set to take the installation shown off the list.
    remove: bool = false,
    /// Set to delete the files of the installation shown, once the player has confirmed it.
    delete: bool = false,
    /// Set to stop the copy that runs.
    cancel_copy: bool = false,
    /// Set to stop deleting.
    cancel_delete: bool = false,
    /// Set to do something with the mods of the installation shown.
    mods: ?ModAction = null,
    /// The picture of the mod the player looks at, drawn by the platform.
    picture: ?Picture = null,
    /// Set to do something with the catalogue of mods.
    catalogue: ?CatalogueAction = null,
    /// Set to change which repositories of mods the game reads.
    repositories: ?RepositoryEdit = null,
    /// The pictures of the mods of the catalogue, drawn by the platform.
    thumbnails: []const Thumbnail = &.{},
    /// The places in the catalogue of the mods on the screen, whose pictures are wanted.
    pictured: std.ArrayList(usize) = .empty,
    /// Set to answer the launcher's question.
    answer: ?Launcher.Answer = null,
    /// Set, when the player clicked for it alone, to open something outside the launcher.
    open: ?Open = null,
};

/// What the player installs the game from, as far as they said. The install screen takes either.
pub const Source = enum { any, images, drive };

/// A mod is named as in its folder.
pub const ModAction = union(enum) {
    /// Read the folder again.
    read,
    choose: []const u8,
    toggle: []const u8,
    /// Move the mod to the place of another, which makes room.
    move: struct { name: []const u8, to: []const u8 },
    apply,
    cancel,
    /// Add the mod that was dropped on the window during this frame.
    add_dropped,
    /// Remove the mod, once the player has confirmed it, and with `saved` what it saved.
    remove: struct { name: []const u8, saved: bool },
    /// Whether the mod that is there already is replaced.
    answer: bool,
    /// Stop adding a mod.
    stop,
};

/// A mod is named by its id.
pub const CatalogueAction = union(enum) {
    /// Read the repositories, unless they were.
    open,
    /// Read them again.
    read,
    /// Stop reading them.
    stop,
    choose: []const u8,
    /// Install the mod, or its newer version.
    install: []const u8,
    /// Install the newer version of each mod that has one.
    update_all,
};

pub const Thumbnail = struct {
    /// The mod's place in the catalogue.
    place: usize,
    picture: Picture,
};

/// A picture, with what Dear ImGui draws it by.
pub const Picture = catalogue_row.Picture;

pub const RemoveEngine = struct {
    id: []const u8,
    /// Whether the player confirmed it, which one in use needs.
    confirmed: bool,
};

pub const Drop = struct { x: f32, y: f32 };

pub const Open = union(enum) {
    /// A text file, by its path.
    file: []const u8,
    folder: []const u8,
    /// A web page, in the browser.
    page: []const u8,
};

/// A folder or a file to ask the player for, with the system's dialog.
pub const Pick = struct {
    /// What it is for.
    what: What,
    kind: enum { folder, file },
    /// The file types the dialog offers. None shows every file.
    filters: []const Filter = &.{},
    /// The folder the dialog opens on.
    start: ?[]const u8 = null,

    pub const What = union(enum) {
        game_folder,
        /// The engine's program, or an archive of the engine.
        engine_file,
        /// Where the installation shown is now.
        moved_folder,
        /// The folder to copy the installation shown in.
        copy_folder,
        /// The folder to copy the installation shown in, as another installation.
        duplicate_folder,
        /// The folder to install the game in.
        install_folder,
        /// The place of the medium that it is for, in the game's `media`.
        disc: usize,
        /// The same, to add to the installation shown.
        added_disc: usize,
        /// The translation to add to it.
        added_translation,
        /// A mod to add: its archive or its folder.
        mod,
        /// The path of the option at this place in the game's install options.
        install_option: usize,
        /// The path one of the game's settings holds.
        game_setting: *const Setting,
    };

    pub const Filter = struct {
        /// A name from the table of strings.
        name: []const u8,
        /// Extensions without their dots, split by semicolons, or `*` for every file.
        pattern: []const u8,
    };

    /// The filters of a dialog for a medium, whose images have the endings `images`.
    pub fn imageFilters(images: []const u8) []const Filter {
        return gui.frameArena().dupe(Filter, &.{
            .{ .name = strings.install.images, .pattern = images },
            .{ .name = strings.files.all, .pattern = "*" },
        }) catch @panic("out of memory");
    }
};
