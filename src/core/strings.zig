//! Every word the launcher shows, grouped by screen, in American spelling. The screens and the
//! widgets hold none of their own, which `src/architecture.zig` checks, so that a translation can
//! come later without touching them. What belongs to a game, such as its name, comes from the
//! game's description.
//!
//! Where a text has a value in it, the table names the value's place, such as `{version}`, and
//! `fill` puts it in: a translation can then place it elsewhere in the sentence.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The launcher itself: its window and its command line.
pub const launcher = struct {
    pub const name = "OpenReliant Launcher";
    pub const about = name ++ " {version}";
    pub const usage =
        \\usage: openreliant-launcher [options]
        \\
        \\  --version              print the version
        \\  --help                 print this
        \\  --play                 start the game as soon as it is ready, as the shortcut on the
        \\                         desktop does
        \\
        \\For development:
        \\  --data-dir <folder>    keep the launcher's files in this folder, not the user's
        \\  --screenshot <file>    draw a screen without showing a window, save it as a .png or
        \\                         .bmp file, and exit; reads and writes no settings unless
        \\                         --data-dir is given too
        \\  --screen <name>        the screen to start on: {screens}
        \\  --size <width>x<height>  the window's size, before the display's scale
        \\  --scale <number>       a scale to use in place of the display's, such as 1.5
        \\
    ;
    /// A second start, when the launcher that runs doesn't show its window.
    pub const silent_title = name ++ " is already open";
    pub const silent = "It doesn't answer. It may still be closing.\n\nWait a moment and start it again, or end the one that is open.";
};

/// The question of the first start, `src/screens/first.zig`.
pub const first = struct {
    pub const title = "Where is your game?";
    pub const images = "Disc images";
    pub const images_what = "Files made from the {game} discs";
    pub const drive = "Discs in a drive";
    pub const drive_what = "The {game} discs themselves";
    pub const folder = "A game already installed";
    pub const folder_what = "The folder {game} is in, which stays where it is";
};

/// The line about the engine, `src/screens/engine_line.zig`.
pub const engine_line = struct {
    pub const missing = "The game needs {engine}.";
    pub const ready = "{engine} {version} is ready.";
    pub const download = "Download it";
    pub const use_file = "Use a file I have";
};

/// Words that several screens share.
pub const common = struct {
    pub const play = "Play";
    pub const choose = "Choose";
    pub const change = "Change";
    pub const cancel = "Cancel";
    pub const save = "Save";
    pub const back = "Back";
    pub const version = "Version {version}";
    pub const none = "None";
    pub const file = "File";
    pub const folder = "Folder";
    pub const clear = "Clear";
    pub const on = "On";
    pub const off = "Off";
};

/// The home screen, `src/screens/home.zig`.
pub const home = struct {
    pub const no_game = "Install {game} from its discs, or choose the folder it is installed in.";
    pub const checking = "Checking...";
    pub const importing = "Checking and unpacking {file}...";
    pub const playing = "{game} is running.";
    /// An install that an earlier launcher started, which outlived it (`Launcher.installLeftRuns`).
    pub const install_left = "An earlier install of {game} is still running. You can resume it when it ends.";
    pub const folder = "Game folder";
    pub const installation = "Installation";
    pub const none = "None yet";
    pub const getting = "You can play as soon as the download is over.";
    pub const cancel_download = "Cancel download";
    pub const again = "Play again";
    /// Under the engine, to switch to another one.
    pub const use_kept = "Use the launcher's version {version}";
    pub const use_own = "Use your copy in {folder}, version {version}";
    pub const manage_engine = "Let the launcher look after {engine}";
    /// An installation that stays on a version (`Launcher.stayOn`).
    pub const stays = "This installation stays on this version. Updates don't change it.";
    pub const stays_gone = "This installation stays on this version, which isn't on this computer.";
    pub const follow = pin.again;
    pub const follow_version = pin.again ++ ", with version {version}";
    pub const looking_for = "Looking for {engine} {version}...";
    pub const looking = "Looking for the latest {engine}...";
    pub const downloading = "Downloading {engine} {version}: {done} of {total}";
    pub const unpacking = "Checking and unpacking {engine} {version}...";
    pub const canceling = "Canceling...";
    pub const copying = "Copying {game} to {folder}.";
    pub const stopping = "Stopping the copy...";
    pub const deleting = "Deleting {folder}.";
    pub const progress = "{done} of {total}";
    pub const show_install = "Show install";
    pub const mods_waiting = "Ready to play. The changes to the mods aren't applied yet.";
    pub const open_log = "Open log";
    pub const report = "Report";
};

/// A newer version of the engine, next to Play (`src/core/updates.zig`).
pub const update = struct {
    pub const available = "{engine} {version} is available";
    pub const left = "You went back to {engine} {current}. {version} is still available.";
    pub const external = "{engine} {version} is available. Your own copy, which the launcher doesn't update.";
    pub const stays = "{engine} {version} is available. This installation stays on {pinned}.";
    pub const install = "Update to {version}";
    pub const install_left = "Use {version} again";
    pub const page = "Release page";
};

/// Whether an installation follows updates or stays on a version (`src/screens/pin.zig`). Going back is
/// something else: it changes the version of every installation that follows.
pub const pin = struct {
    pub const label = "{engine} version";
    pub const explanation = "Follow updates to play with the version in use, or stay on one version.";
    pub const follow = "Follow updates";
    pub const follow_now = "Follow updates (now {version})";
    pub const again = "Follow updates again";
    pub const own = "Your copy, version {version}";
    pub const stay = "Stay on {version}";
    pub const stay_gone = "Stay on {version} (not on this computer)";
};

/// The screen of the engine's versions, `src/screens/versions.zig`.
pub const versions = struct {
    pub const open = "Versions";
    pub const title = "{engine} versions";
    pub const about = "The versions on this computer. Games are played with the one in use.";
    pub const none = "No version is on this computer yet.";
    pub const in_use = "In use";
    /// The version in use when no installation follows it.
    pub const followed = "For installations that follow updates";
    pub const stays = "{installations}: stays on this version";
    pub const others = "{installation} stays on {engine} {version}. This page is for those that follow updates.";
    pub const external = "Your own copy: {file}";
    pub const too_old = "Too old for this launcher";
    pub const unusable = "Can't be started: {reason}";
    pub const stranger = "Isn't {engine} any more";
    pub const use = "Use";
    pub const remove = "Remove";
    pub const forget = "Remove from list";
    pub const go_back = "Go back to {version}";
    pub const check = "Check for updates";
    pub const checking = "Looking for a newer version...";
    pub const check_failed = "Newer versions can't be looked for: {reason}.";
    pub const latest = "No newer version is out.";
    pub const removing = "Removing...";
    pub const confirm = "{engine} {version} is in use. Without it, {game} is played with version {next}.";
    pub const confirm_last = "{engine} {version} is in use. Without it, {game} can't be played until you get another version.";
    pub const confirm_stays = "Without {engine} {version}, these installations can't be played until you get it back or have them follow updates: {installations}.";
    pub const remove_anyway = "Remove anyway";
    pub const keep = "Keep it";
};

/// The question about the engine that came with a game, `src/screens/beside.zig`.
pub const beside = struct {
    pub const title = "Who looks after {engine}?";
    pub const found = "{engine} {version} came with this game: {file}";
    pub const too_old = "{engine} {version} came with this game, but it is too old for this launcher, which needs {minimum} or later: {file}";
    pub const stranger = "This program came with the game, but it isn't {engine}: {file}";
    pub const unstartable = "This program came with the game, but it can't be started, because {reason}: {file}";
    pub const manage = "Let the launcher do it";
    pub const manage_recommended = manage ++ " (recommended)";
    pub const manage_what = "The launcher keeps a copy of {engine} of its own, and updates it. Yours stays as it is.";
    pub const use = "Use the one that is there";
    pub const use_what = "The launcher runs it where it is, and never changes or deletes it. You update it yourself.";
};

/// The screen that installs from disc images or a drive, `src/screens/install.zig`, and what the
/// launcher says of the files given there (`src/core/discs.zig`).
pub const install = struct {
    pub const title = "Install {game}";
    pub const about = "Put a disc in a drive, or choose an image of each disc.";
    pub const from_discs = "Install from discs";
    pub const images = "Disc images";
    pub const none = "None yet";
    pub const start = "Install";
    pub const about_images = "Choose an image of each disc, or drop it on its field.";
    pub const about_drive = "Put the first disc in a drive. It shows here by itself.";
    pub const waits = "The install starts by itself once {engine} is there.";
    pub const starts_soon = "The install starts in a moment.";
    pub const resuming = "Reading the discs again to resume the install...";
    pub const discs_needed = "To resume the install, choose any disc that is missing and start it again.";

    pub const destination = "Install in";
    pub const unfinished = "An install of {game} here didn't finish. It starts again, over what is there.";
    pub const filled = "This folder holds other files, and {game} would go among them. An empty folder is better.";
    pub const holds_game = "This folder holds {game} already. Add it as an installed game, or choose another folder.";
    pub const reserved = "The launcher keeps its own files here, and may replace or delete them. Choose another folder.";
    pub const unwritable = "This folder can't be written to: {reason}. Choose another one.";
    pub const no_room = "The disk doesn't have enough room: {game} needs {needed}, and {free} is free. Choose a folder on another disk.";

    pub const looking = "Reading the disc...";
    pub const known = "{medium}, {release}";
    pub const unknown = "{medium}, from a release the launcher doesn't know: its {file} is {size} bytes.";
    pub const unknown_offer = unknown ++ " An advanced option installs from it all the same.";
    pub const unneeded = "This is {medium}, which the install leaves out. Choose {wanted} here.";
    pub const report_release = "Report it to {engine}";
    pub const options = "Advanced options";
    pub const options_set = "On: {options}";
    pub const twice = "{medium} is given twice. Choose {wanted} here.";
    pub const installed = "This folder holds {game}, already installed. Add it as an installed game instead.";
    pub const folder = "This folder holds neither {medium} nor {game}. Choose the disc image itself.";
    pub const gone = "This file isn't there any more. Choose it again.";
    pub const unreadable = "This file can't be read: {reason}.";
    pub const no_engine = "The launcher needs {engine} to read the disc, and reads it once {engine} is there.";
    pub const no_tool = "The launcher reads discs with {program}, which can't be started: {reason}. Choose {engine} again.";
    pub const not_image = "This file isn't a disc image. Choose the .bin, .img, .iso or .nrg file of the disc.";
    pub const description = "This file only describes the disc. Choose the data file beside it, such as a .bin or .img file.";
    pub const no_data = "This file only describes the disc, and the data file it needs isn't beside it: {file}. Put it there, or choose the disc image itself.";
    pub const other_disc = "This isn't a {game} disc. Choose another image.";
    pub const damaged = "This disc image is damaged or incomplete: {reason}. Copy it or make it again.";
};

/// The screen of the options of an install, `src/screens/options.zig`.
pub const options = struct {
    pub const title = install.options;
    pub const about = "For the next install of {game}. Most players need none of them.";
};

/// The discs in the machine's drives, on the screens that install (`src/core/drives.zig`).
pub const drives = struct {
    pub const drive = "In {drive}";
    pub const use = "Use";
    pub const later = "Asked for once {medium} is installed";
    pub const unreadable = "This disc can't be read: {reason}. Clean it, or try another drive.";
    pub const unmounted = "The system hasn't opened this disc. Open it in your file manager.";
    pub const insert = "Insert {medium}. The install goes on by itself once the disc is read.";
    pub const without = "Go on without {medium}";
};

/// The screen of the install that runs, `src/screens/installing.zig`.
pub const installing = struct {
    pub const running = "Installing {game} in {folder}. You can use the launcher meanwhile.";
    pub const done = "{game} is installed in {folder}.";
    pub const without = "{medium} isn't installed. The game works without it, but lacks what is on it. You can add it later.";
    pub const without_translation = "The game keeps its own text, because the translation wasn't added. {reason} You can add one later.";
    pub const said = "{engine} said: {text}";
    pub const canceled = "The install was stopped, so {game} can't be played yet. You can resume it now or later.";
    pub const runs = "In progress";
    pub const waits = "Waiting for the disc";
    pub const over = "Done";
    pub const passed = "Skipped";
    pub const stopped = "Stopped here";
    pub const file = "{step}: {file}";
    pub const progress = "{step}: {done} of {total}";
    pub const cancel = "Cancel install";
    pub const again = "Try again";
    pub const show_log = "Show log";
    pub const show_steps = "Show steps";
};

/// The shortcut on the desktop that the screen of an install offers once the install has succeeded,
/// `src/core/desktop.zig`.
pub const shortcut = struct {
    pub const make = "Shortcut on the desktop";
    pub const no_desktop = "Shortcut not made: the system gives no desktop folder.";
    pub const name_taken = "Shortcut not made: other files on the desktop have its name. Rename or remove one, then try again.";
    pub const unwritable = "Shortcut not made: the desktop folder can't be written to. Check its permissions, then try again.";
};

/// The screen that adds something to an installed game, `src/screens/complete.zig`, and what the screen
/// of the install says of it.
pub const complete = struct {
    pub const open = "Discs and text";
    pub const title = "Add to {game}";
    pub const about = "Your settings, mods and saved games stay as they are.";
    pub const getting = "You can add it as soon as the download is over.";
    pub const discs = "Discs";
    pub const text = "Text";
    pub const missing = "Not installed yet";
    pub const installed = "Installed already. Give it again only to repair it.";
    pub const needed = "Needed again to bring the original text back";
    pub const language = "Language";
    pub const keep = "As it is";
    pub const translation = "Fan translation";
    pub const original = "Original text";
    pub const from_disc = "A translation replaces the original text, which only {medium} still has. Give that disc again, of the release you installed.";
    pub const start = "Add";
    pub const running = "Adding to {game} in {folder}. You can use the launcher meanwhile.";
    pub const done = "Everything you chose is now in {folder}.";
    pub const canceled = "Nothing was added. {game} is as it was.";
    pub const kept = "{game} is as it was.";
};

/// The question before the launcher closes, in `src/screens/confirm.zig`.
pub const closing = struct {
    pub const title = "Close the launcher?";
    pub const complete = "Something is being added to {game}. Closing stops that, and leaves the game as it was.";
    pub const install = "{game} is being installed. Closing stops the install, which you can resume later.";
    pub const copy = "{game} is being copied. Closing stops the copy, and removes what was copied.";
    pub const delete = "The files of {game} are being deleted. Closing stops that halfway: the files already deleted are gone, and the game can't be played.";
    pub const mod = "A mod is being added to {game}. Closing stops that, and leaves nothing of the new mod.";
    pub const archive = "{engine} is being added. Closing stops that, and the archive has to be chosen again.";
    pub const download = "{engine} is being downloaded. Closing stops the download, which starts again from the beginning the next time.";
    pub const stay = "Keep it open";
    pub const close = "Close";
};

/// The screen of the game's settings, `src/screens/settings.zig`.
pub const settings = struct {
    pub const title = "Settings";
    pub const about = "Saved as you change them, for {game} in {folder}.";
    pub const playing = "{game} is running, and saves its settings as it ends. Change them after that.";
    pub const no_game = "Choose the folder {game} is installed in first.";
    pub const reset = "Reset";
    pub const reset_to = "Reset to {value}";
    pub const reset_all = "Reset all";
    pub const ask_reset = "Put every setting on these pages back to its default? Keys, controllers, mods and what the launcher doesn't know stay.";
    /// Under a setting: what the file has that the setting doesn't offer.
    pub const ignored = "The file says {value}, which the game leaves out.";
    pub const past = "The file says {value}, which isn't offered here.";
    pub const needs = "Needs {what}.";
    pub const no_hdr = "Your display isn't in HDR now. Turn it on in the system's settings first.";
    /// Under a page: the settings that the engine is too old for.
    pub const too_new = "Not in {engine} {version}: {settings}.";
};

/// The screen of the launcher's own settings, `src/screens/preferences.zig`, and the settings
/// themselves (`src/core/preferences.zig`).
pub const preferences = struct {
    pub const title = "Launcher settings";
    pub const open = "Launcher settings";
    pub const about = "Saved as you change them.";
    pub const groups = struct {
        pub const playing = "Playing";
        pub const updates = "Updates";
    };
    pub const while_playing = struct {
        pub const label = "When the game starts";
        pub const explanation = "A closed launcher comes back only to say why the game stopped with an error.";
        pub const stay = "Keep the launcher open";
        pub const minimize = "Minimize the launcher";
        pub const close = "Close the launcher";
    };
    pub const start_game = struct {
        pub const label = "Start the game right away";
        pub const explanation = "A few seconds after the launcher opens, when everything is in order. You can stop it there.";
    };
    pub const check_updates = struct {
        pub const label = "Check for updates";
        pub const explanation = "Of the engine, the mods and the launcher. When off, the launcher connects only when you ask it to.";
    };
    pub const automatic_updates = struct {
        pub const label = "Install engine updates automatically";
        pub const explanation = "Without asking first.";
    };
    pub const prereleases = struct {
        pub const label = "Offer pre-releases of the engine";
        pub const explanation = "Versions still being tested.";
    };
    pub const older_versions = struct {
        pub const label = "Older engine versions to keep";
        pub const explanation = "To go back to. The others are removed after an update.";
    };
};

/// The screen before the game that starts right away, `src/screens/starting.zig`.
pub const starting = struct {
    pub const checking = "Checking that everything is in order...";
    pub const updating = "Updating {engine} first...";
    pub const soon = "{game} starts in {seconds}...";
    pub const now = "Start now";
    pub const stay = "Stay in the launcher";
    pub const why = "Stay in the launcher to turn this off in its settings.";
};

/// The screen about the launcher, `src/screens/about.zig`.
pub const about = struct {
    pub const open = "About";
    pub const title = "About";
    pub const free = "Free software. It keeps no statistics, and has no account.";
    pub const versions = "Versions";
    pub const program = "{name} {version}, for {system}";
    pub const engine = "{engine} {version}";
    pub const no_engine = "{engine}: none yet";
    pub const links = "Links";
    pub const project = "Launcher's project";
    pub const report = "Report a launcher problem";
    pub const log = "Launcher's log";
    pub const engine_project = "{engine}'s project";
    pub const licenses = "Licenses";
    pub const license = "The license of a part of the launcher.";
    pub const read = "Read";
    pub const open_page = "Open";
    pub const check = "Check for updates";
    pub const checking = "Looking for a newer launcher...";
    pub const check_failed = "A newer launcher can't be looked for: {reason}.";
    pub const latest = "No newer launcher is out.";
    /// A newer version of the launcher itself (`src/core/own_update.zig`).
    pub const available = "{name} {version} is available.";
    pub const release_page = "Release page";
};

/// The options an installation is started with: their screen, `src/screens/launch_options.zig`, and how the
/// home screen recalls them.
pub const launch_options = struct {
    pub const title = "Launch options";
    pub const about = "For {name}. The ones under \"" ++ every_start ++ "\" are saved. The others are for one start.";
    pub const no_game = "Choose the folder {game} is installed in first.";
    /// The headings: how long the options under them last.
    pub const every_start = "Every start";
    pub const next_start = "Next start only";
    pub const refused = "{option} can't be used like this: {reason}";
    /// About the mods that the options name.
    pub const missing_mods = "Not in the {folder} folder, so {engine} would skip: {names}.";
    /// On the home screen, before the options.
    pub const every_start_with = "Every start with: {options}";
    pub const next_start_with = "Next start only, with: {options}";
    pub const between = ", ";
    pub const set = "{option}: {value}";
    pub const off = "{option}: off";
    pub const more = "...";
};

/// The screen of what the engine lists, `src/screens/listing.zig`.
pub const listing = struct {
    pub const title = "Checks";
    pub const running = "Asking {engine}...";
    pub const failed = "{engine} can't answer: {reason}.";
    pub const partial = "{engine} stopped before the end, so this may not be all.";
    pub const nothing = "{engine} answered nothing.";
    pub const copy = "Copy";
    pub const again = "Check again";
};

/// The screen of the installations, `src/screens/library.zig`.
pub const library = struct {
    pub const title = "Installations";
    pub const about = "Play and the other screens use the one you pick.";
    pub const add_folder = "Add installed game";
    pub const rename = "Rename";
    pub const duplicate = "Duplicate";
    pub const delete = "Delete files";
    /// The question before the files are deleted.
    pub const confirm = "Delete {folder}?";
    pub const confirm_mods = "Changes to its mods aren't applied yet.";
    pub const confirm_what = "Everything in this folder is deleted, saved games included. It can't be undone.";
};

/// The screen of the mods, `src/screens/mods.zig`.
pub const mods = struct {
    pub const title = "Mods";
    pub const apply = "Apply";
    pub const cancel = "Cancel changes";
    pub const refresh = "Refresh";
    pub const search = "Search";
    pub const filters = struct {
        pub const all = "All";
        pub const on = "On";
        pub const off = "Off";
        pub const updates = "Updates";
    };
    pub const downloading = "Downloading {name}...";
    /// When others follow.
    pub const downloading_more = "Downloading {name}, then {count} more...";
    pub const update_available = "Version {version}, update to {newer} available";
    pub const reading = "Reading the mods...";
    pub const unread = "The mods can't be read: {reason}.";
    pub const none = "No mods yet. Add one, or drop it here. The game reads them from the {folder} folder in its own.";
    pub const add = "Add mod";
    pub const add_folder = "Add folder";
    /// The filter of the system's file dialog.
    pub const files = "Mods";
    pub const adding = "Adding {file}...";
    pub const removing = "Removing {name}...";
    pub const progress = "{done} of {total}";
    pub const remove = "Remove";
    pub const no_match = "No mod like that.";
    pub const beyond = "The game's own screen lists {most} mods. {count} more are in the folder, and stay as they are.";
    pub const playing = "{game} is running. Changes to the mods can be applied when it ends.";
    pub const author = "By {author}";
    pub const checking = "Checking the archive...";
    pub const replaces = "Replaces files of";
    pub const replaced_by = "Has files replaced by";
    // Why a mod won't load.
    pub const unreadable = "Can't be opened: {reason}";
    pub const engine_too_old = "Needs {engine} {version} or later";
    pub const damaged = "Damaged: doesn't match its checksum";
    pub const checksum_unread = "Its checksum file can't be read: {reason}";
    pub const checksum_malformed = "Its checksum file isn't one";
    pub const checksum_for_another = "Its checksum file is for another archive";
    pub const checksum_gone = "Was downloaded, and its checksum file is missing";
    pub const needs_missing = "Needs {name}, which is missing";
    pub const needs_off = "Needs {name}, which is off";
    pub const needs_after = "Needs {name}, which loads after it";
    pub const needs_failed = "Needs {name}, which doesn't load";
    // What else the player should know of one.
    pub const twin = "Also there as {name}. The game loads both when both are on.";
    pub const unlistable = "Always on, and loads last: the game's settings can't hold its name. Rename it to change that.";
    pub const manifest_unread = "Its {file} can't be read: {reason}. The game loads the mod without it.";
};

/// The screen of the catalogue of mods, `src/screens/catalogue.zig`.
pub const catalogue = struct {
    pub const open = "Get mods";
    pub const title = "Get mods";
    pub const reading = "Reading {names}...";
    pub const not_read = "Not read: {names}. Refresh to read them.";
    pub const unread = "{name} can't be read: {reason}. Its mods are left out. Refresh to try again.";
    pub const no_repository = "No mod repository in the game's settings.";
    pub const none = "The catalog has no mods.";
    pub const refresh = "Refresh";
    pub const search = "Search";
    pub const all = "All";
    pub const updates = "Updates";
    pub const up_to_date = "Your mods are up to date.";
    /// The group of the mods without a category.
    pub const other = "Other mods";
    /// Where a mod is, in a word or two.
    pub const installed = "Installed";
    pub const update = "Update";
    pub const engine_too_old = "Needs newer {engine}";
    pub const size = "{size} to download";
    pub const category = "In {category}";
    pub const repository = "From {name}";
    pub const install = "Install";
    pub const install_again = "Install again";
    pub const up_to_date_one = "Installed, and up to date.";
    pub const by_hand = "Installed by hand, in the folder {folder}.";
    /// The mod came from this one, so another repository's isn't offered.
    pub const origin_unread = "Installed from {name}, which can't be read now.";
    pub const page = "Web page";
    pub const needs_engine = "Needs {engine} {version} or later. You have {current}.";
    pub const update_engine = "Update {engine} to {version}";
    pub const own_engine = "Your own copy, which the launcher doesn't update.";
    pub const stays = "This installation stays on its version.";
    pub const no_engine_yet = "No release of {engine} that recent is out yet.";
    pub const update_all = "Update all ({count})";
};

/// The screen of the repositories of mods, `src/screens/repositories.zig`.
pub const repositories = struct {
    pub const open = "Repositories";
    pub const title = "Mod repositories";
    pub const about = "A mod comes from the first repository that has it.";
    pub const none = "No repository, so no catalog, here or in the game.";
    pub const unread = "Can't be read: {reason}.";
    pub const up = "Up";
    pub const down = "Down";
    pub const remove = "Remove";
    pub const add_official = "Add the official repository";
    pub const add_title = "Add a repository";
    pub const name = "Name, such as My mods";
    pub const address = "Address, such as https://example.com/mods.json";
    pub const add = "Add";
    pub const name_unwritable = "The name can't start with [ or have an equals sign in it.";
    pub const name_taken = "{name} is already in the list.";
    pub const not_address = "The address must be a full one that starts with https://, without spaces.";
};

/// The questions about one mod, `src/screens/mod_questions.zig`.
pub const mod_questions = struct {
    pub const replace_title = "Replace {name}?";
    pub const replace_about = "The one that is there is deleted. Its place in the order, whether it is on, and what it saved stay.";
    pub const replace = "Replace";
    pub const keep = "Keep it";
    pub const remove_title = "Remove {name}?";
    /// What goes: a line for each.
    pub const remove_about = "This is deleted, and can't be undone:";
    pub const folder = "The folder {path}, with all it holds";
    pub const archive = "The file {path}";
    pub const link = "The link {path}. What it leads to stays.";
    pub const checksum = "Its checksum file";
    pub const lines = "Its lines in {file}";
    pub const saved = "Delete what it saved too: {path}";
    pub const twin_stays = "{name} is another mod, and stays.";
    pub const cannot = "This can't be done now. See the Mods screen for the reason.";
    pub const remove = "Remove";
};

/// The question about changes to the mods that aren't applied, `src/screens/unapplied.zig`.
pub const unapplied = struct {
    pub const title = "Changes to the mods aren't applied";
    pub const play = "{game} would start with the mods as they were.";
    pub const close = "They are lost when the launcher closes. They are for:";
    pub const remove = "They are lost once {name} is off the list.";
    pub const cannot = "They can't be applied now. Cancel, and see the Mods screen for the reason.";
    pub const apply = "Apply";
    pub const play_without = "Play without them";
    pub const close_without = "Close without them";
    pub const remove_without = "Remove without them";
};

/// The states of an installation in a word or two, for a list of them.
pub const state_labels = struct {
    pub const ready = "Ready";
    pub const partial = "Without {lacks}";
    pub const incomplete = "Incomplete";
    pub const not_found = "Not found";
    pub const not_writable = "Not writable";
    pub const no_engine = "No engine";
    pub const no_version = no_engine;
};

/// The states of an installation (`src/core/state.zig`): why it is in one, and what to do about it.
pub const states = struct {
    pub const ready = "Ready to play.";
    pub const partial = "Ready to play, without {lacks} of {media}. You can add them.";
    pub const incomplete = "{game} can't be played: its install, or its deletion, didn't finish. Resume the install, or delete what is there.";
    /// In a folder that the launcher didn't make.
    pub const incomplete_there = "{game} can't be played: its install didn't finish. Resume the install, or remove it from the list. The launcher deletes only a folder it made, and this isn't one.";
    pub const gone = "The folder of {game} isn't there any more. Find where it is now, or remove it from the list.";
    pub const missing = "The folder doesn't hold {game} any more: {file} is missing. Find where the game is now, or remove it from the list.";
    pub const disc_files = "The folder holds the files of a disc now, not {game}. Find where the game is now, or remove it from the list.";
    pub const moved = "{game} is in {folder} now. Find it there, or remove it from the list.";
    pub const unreadable = "The folder of {game} can't be read: {reason}. Find where the game is now, or remove it from the list.";
    pub const not_writable = "{game} can't keep its settings and your progress in its folder: {reason}. Copy it to a folder of yours.";
    pub const no_engine = "Download {engine}, or choose a copy or an archive of it already on this computer, to play {game}.";
    pub const no_version = "This installation stays on {engine} {version}, which isn't on this computer. Get it back, or follow updates again.";
    pub const engine_unstartable = "{file} can't be started: {reason}. Choose {engine} again.";
};

/// What the player can do with an installation, on buttons.
pub const actions = struct {
    pub const change_settings = "Settings";
    pub const complete = "Add {lacks}";
    pub const resume_install = "Resume install";
    pub const change_mods = "Mods";
    pub const locate = "Find it";
    pub const copy = "Copy elsewhere";
    pub const download_engine = "Download {engine}";
    pub const get_version = "Get version {version} back";
    pub const follow_updates = pin.again;
    pub const choose_engine = "Choose {engine}";
    pub const open_folder = "Open folder";
    pub const remove = "Remove from list";
};

/// The filters of the system's file dialog.
pub const files = struct {
    pub const programs = "Programs and archives";
    pub const all = "All files";
};

/// What went wrong, why, and what the player can do (`src/core/problem.zig`).
pub const problems = struct {
    pub const file_missing = "{folder} doesn't hold {game}: {file} is missing. Choose the folder the game is installed in.";
    pub const no_folder = "{folder} isn't there. Choose the folder {game} is installed in.";
    pub const disc_files = "{folder} holds the files of {medium}, not the installed {game}. Choose the folder the game is installed in.";
    pub const folder_unreadable = "{folder} can't be read: {reason}.";
    pub const newer_system = "{engine} needs {system} or later.";
    pub const not_engine = "{file} isn't {engine}. Choose the archive of one of its releases, or the {program} program in it.";
    pub const engine_too_old = "{engine} {version} is too old for this launcher. Get version {minimum} or later.";
    pub const engine_unstartable = "{file} can't be started: {reason}.";
    pub const game_unstartable = "{game} didn't start, because {file} can't be run: {reason}. Choose {engine} again.";
    pub const game_failed = "{game} stopped with an error.";
    pub const game_failed_why = "{game} stopped with an error: {reason}";
    pub const install_unkept = "Nothing was installed, because the launcher can't save its list of installations: {reason}.";
    pub const no_room_to_add = "The disk of {folder} doesn't have enough room: this needs {needed} for a while, and {free} is free. Make room on it, then try again.";
    pub const no_folder_to_add = "Nothing was added, because {folder} can't be used now: {reason}.";
    pub const no_game_to_add = "Nothing was added, because {folder} doesn't hold {game} any more.";
    pub const not_opened = "{what} can't be opened: {reason}.";
    pub const not_kept = "Your choices can't be saved, and will be lost when the launcher closes: {reason}.";
    pub const game_settings_unread = "{file} can't be read: {reason}. The settings can't be changed.";
    pub const game_settings_not_kept = "The change wasn't saved, because {file} can't be written: {reason}.";
    pub const already_listed = "{folder} is another installation in the list. Choose the folder this one is in now, or remove it from the list.";
    pub const no_room = "The disk of {folder} doesn't have enough room: the copy needs {needed}, and {free} is free. Choose a folder on another disk.";
    pub const copy_failed = "{game} wasn't copied, because of {path}: {reason}.";
    pub const copy_left = "The launcher couldn't remove its unfinished files of {game}. Delete {folder} yourself.";
    pub const files_held = "{folder} holds files of {game} that the launcher couldn't put back. Keep that folder. Close the programs that use the game, then start the launcher again.";
    pub const delete_refused = "{folder} wasn't deleted, because {reason}. You can still remove it from the list, which leaves its files alone.";
    pub const delete_failed = "{folder} wasn't deleted, because of {path}: {reason}. Close the programs that use it, and try again.";
    pub const delete_stopped = "Only a part of {folder} was deleted, because of {path}: {reason}. Close the programs that use it, and delete the files again.";
    pub const delete_unkept = "Nothing was deleted, because the launcher's settings can't be saved: {reason}.";
    pub const one_mod_at_a_time = "Those are several files or folders. Add one mod at a time: its archive, its folder or a .zip.";
    pub const mod_not_fetched = "{name} can't be downloaded: {reason}. Try again later.";
    pub const mod_not_added = "{file} wasn't added, because of {path}: {reason}.";
    pub const mod_not_removed = "{name} wasn't removed: {reason}. Close the programs that use it, and try again.";
    pub const mod_has_folders = "{name} was added. {game} leaves out the folders in it, and only reads the files directly in the mod.";
    pub const mod_left = "The change was made, but {path} couldn't be deleted. {path} does no harm, and you can delete it yourself.";
    pub const mods_left_out = "Not updated, since you added them yourself: {names}. Update them one at a time.";
    pub const no_dialog = "The system's file dialog didn't open: {reason}.";
    pub const no_thread = "The launcher can't do this now: {reason}. Try again.";
    pub const download_failed = "{engine} can't be downloaded: {reason}. Try again, or choose a copy of {engine} already on this computer.";
    pub const no_release = "No release of {engine} is out yet. Choose a copy already on this computer.";
    pub const release_gone = "{engine} {version} isn't among the releases any more. Follow updates again, or choose an archive of that version.";
    pub const release_too_old = "No release of {engine} recent enough is out yet: the latest is {version}, and this launcher needs {minimum} or later. Choose the archive of a later one if you have it, or open the launcher again once it is out.";
    pub const release_unready = "{engine} {version} is out, but its files for this computer aren't there yet. Try again later.";
    pub const digest_wrong = "{file} doesn't match its checksum, and was deleted. Download it again.";
    pub const version_not_removed = "{engine} {version} can't be removed: {reason}. Try again.";
    pub const version_holds = "{engine} {version} wasn't removed: its folder holds {path}, which isn't part of it. Move that to another folder first.";
    pub const version_elsewhere = "{file} isn't in the launcher's folder. It was taken off the list, and its files were left alone.";
    pub const import_failed = "{file} can't be added: {reason}.";
    pub const archive_not_engine = "{file} isn't an archive of {engine}.";
    pub const archive_holds = "{engine} wasn't added: the folder of this version holds {path}, which isn't part of it. Move that to another folder, and add {engine} again.";
    pub const archive_damaged = "{file} is damaged or incomplete. Download it again.";
    pub const archive_other_target = "{file} is for {target}. This computer needs the one for {needed}.";
    pub const archive_unofficial = "{file} isn't the official archive of {engine} {version}: it is damaged, or was changed. Download it again, unless you built it yourself.";
    pub const archive_uncompared = "{file} couldn't be compared with the official archive of {engine} {version}: {reason}.";
    pub const archive_unlisted = "{file} couldn't be compared with the official archive of {engine} {version}: its release has no checksum for it.";
};

/// The screen of a problem that stops the player, `src/screens/problem.zig`.
pub const problem = struct {
    pub const titles = struct {
        pub const engine = "{engine} is missing";
        pub const install = "{game} isn't installed";
        pub const complete = "Nothing was added to {game}";
        pub const crash = "{game} crashed";
        pub const start = "{game} can't be played";
        pub const copy = "The copy stopped";
        pub const delete = "Deleting stopped";
    };
    /// After the game stopped with an error, whose reason the player may not understand.
    pub const crash_advice = "Play again. If it stops again, read the log, or report it to {engine} with the log.";
    pub const releases = "See releases";
    pub const not_now = "Not now";
};

/// Why what the player gave isn't added to the mods (`src/core/mod_change.zig`), and what to do.
pub const mod_refusals = struct {
    pub const no_mod = "There is no mod in {file}. Choose a {extension} archive, a mod's folder, or a .zip that holds one.";
    pub const several = "{file} holds several mods: {names}. Unpack it if it is an archive, then add them one by one.";
    pub const holds_mods = "{file} holds the mods of {game} already. Choose the folder of one mod.";
    pub const unreadable = "{game} can't open the mod in {file}: {reason}. Get it again.";
    pub const checksum_differs = "{file} doesn't match the checksum file beside it: it is damaged, or is another version. Get both again.";
    pub const zip_damaged = "{file} is damaged or incomplete, or isn't a .zip. Get it again.";
    pub const zip_unsafe = "{file} has a file whose name isn't allowed, so nothing of it was added. Get it from another place.";
    pub const zip_too_large = "{file} isn't added: it holds more than the disk has room for, or than a mod can.";
    pub const bad_name = "{game} can't have a mod called {name}. Rename it, and add it again.";
    pub const twin = "{name} is already among the mods, and {game} would load both. Remove {name}, then add {file} again.";
    pub const by_hand = "{name} is among the mods as a folder that you put there, and was left alone. Remove it, then install {file} again.";
    pub const digest_differs = "{file} wasn't installed: what came isn't what the repository says. Try again later.";
    pub const no_room = "The disk of the game doesn't have enough room for {file}: {needed} is needed, and {free} is free.";
};

/// Why the launcher doesn't delete a folder (`src/core/delete.zig`), to follow "because".
pub const refusals = struct {
    pub const not_made = "the launcher didn't make it";
    pub const another = "it isn't the folder that the launcher made, but another one with its name";
    pub const root = "it is the root of a disk";
    pub const link = "it is a link to another folder";
    pub const keeps = "it holds {place}, which has to stay";
    pub const gone = "it isn't there";
    pub const other = "it doesn't hold {game} any more";
    pub const unreadable = "the launcher can't tell what it is: {reason}";
};

/// What the file says that marks a game's folder as not whole (`src/core/mark.zig`).
pub const mark = "OpenReliant Launcher was installing or deleting a game in this folder, and hasn't finished. What is here may look whole and isn't. The launcher deletes this file once the game is installed.\n";

/// The file kept when the game stops with an error (`src/core/crash.zig`).
pub const crash = struct {
    pub const heading =
        \\{game} stopped with an error.
        \\
        \\Engine:  {engine}
        \\System:  {system}
        \\Started: {started}
        \\Ended:   {ended}, {how}
        \\
    ;
    pub const part = "\n==== {name} ====\n\n";
    pub const errors = "Last messages";
    pub const code = "with code {code}";
    pub const code_end = "with a code whose last 8 bits are {code}";
    pub const signal = "by signal {signal}";
    pub const unknown = "in a way the system didn't tell";
};

/// Why an install stopped, and what the player can do (`src/core/install.zig`). What the installer said
/// of it stands beside these.
pub const install_problems = struct {
    pub const gone = "{path} isn't there any more. Choose it again.";
    pub const not_image = "{path} isn't a disc image. Choose the disc again.";
    pub const other_disc = "{path} isn't a {game} disc. Choose the disc again.";
    pub const twice = "{medium} was given twice. Choose an image of each disc.";
    pub const needs = "{game} isn't in this folder yet, so {medium} is needed to install it.";
    pub const unknown_release = "{engine} doesn't know this release, so it can't be installed.";
    pub const not_translation = "{path} isn't a translation that {engine} can read. Choose the folder that holds its files, or the program that installs it.";
    pub const translation_lacks = "{path} isn't a whole translation: it doesn't have {file}. Choose another one.";
    pub const translation_damaged = "The translation {path} is damaged. Copy it or download it again.";
    pub const translation_unreadable = "The translation {path} can't be read: {reason}.";
    pub const a_disc = "A disc";
    pub const damaged = "{medium} can't be read. Its image is damaged or incomplete. Copy it or make it again.";
    pub const damaged_after = "{medium} can't be read to its end: the install stopped after {file}. Its image is damaged or incomplete. Copy it or make it again.";
    pub const lacks = "{medium} doesn't have {file}, which the game needs. Choose another image of it.";
    pub const unwritable = "The folder can't be written, so {game} isn't installed: {reason}. Choose another folder.";
    pub const unwritable_added = "The game's folder can't be written, so nothing was added: {reason}. Close the programs that use it, and try again.";
    pub const full_added = "The disk is full, so nothing was added. Make room on it, then try again.";
    pub const busy = "Another program uses a disc image or the game's folder. Close it and try again.";
    pub const full = "The disk is full. Make room on it, or choose a folder on another disk.";
    pub const unstartable = "{engine}'s installer can't be run: {reason}.";
    pub const other = "{engine}'s installer stopped. The log may say why.";
};

/// The file that keeps the log of an install (`src/core/install.zig`).
/// Lines of the launcher's own log (`src/core/log.zig`).
pub const launcher_log = struct {
    pub const started = "{name} {version} for {system} opens.";
    pub const downloading = "Downloading {engine} {version}.";
    pub const latest = "(the latest)";
    pub const added = "{engine} {version} is in the store.";
    pub const official = "The archive of {engine} {version} matches the official one.";
    pub const problem = "{text} [{id}]";
    pub const installing = "Installing in {folder}.";
    pub const completing = "Adding to the game in {folder}.";
    pub const install_done = "The install succeeded.";
    pub const install_canceled = "The install was stopped.";
    pub const game_started = "The game starts with {engine} {version}.";
    pub const game_ended = "The game ended.";
    pub const install_left_ended = "The install that an earlier launcher started has ended.";
    pub const left_waiting = "The launcher closes without waiting for a search for a server or a drive that doesn't answer.";
};

pub const install_log = struct {
    pub const heading =
        \\Install of {game}
        \\
        \\Engine:  {engine}
        \\Started: {started}
        \\Folder:  {folder}
        \\
    ;
    pub const completion =
        \\Added to {game}
        \\
        \\Engine:  {engine}
        \\Started: {started}
        \\Folder:  {folder}
        \\
    ;
    pub const original = "Text:    the game's own\n";
    pub const source = "{medium}:  {path}\n";
    pub const unknown_release = "Release: unknown\n";
    pub const translation = "Text:    {path}\n";
    pub const done = "\nThe install succeeded.\n";
    pub const failed = "\nThe install failed.\n";
    pub const canceled = "\nThe install was stopped.\n";
};

/// Why something failed, to follow a colon.
pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "it isn't there",
        error.AccessDenied, error.PermissionDenied => "access is denied",
        error.FileBusy => "another program is using it",
        error.NotDir => "it isn't a folder",
        error.OnDisc => "it is on a disc, and the launcher starts no program from a disc",
        error.InMod => "it came with a mod, and the launcher starts no program from a mod",
        error.InvalidExe => "it isn't a program for this system",
        error.NoSpaceLeft => "the disk is full",
        error.ReadOnlyFileSystem => "the disk is read-only",
        error.PathAlreadyExists => "something is there already",
        error.TookTooLong => "it takes too long",
        error.StreamTooLong => "it writes too much",
        error.Reserved => "the launcher keeps its own files there",
        error.InsideItself => "it is inside the folder to copy",
        error.Unfinished => "an install or a deletion there didn't finish",
        error.LinkToFolder => "it is a link to another folder",
        error.NotOurs => "something else has the name .launcher in the folder of the mods",
        error.OtherDisk => "it is on another disk",
        error.DirNotEmpty => "something was added to it",
        error.NotKept => "the launcher's settings file can't be read",
        error.Unwritable => "the path has characters the settings file can't hold",
        error.NoFolder => "the system gives the launcher no folder for its files",
        error.NoNetwork => "there is no connection to the server",
        error.NoSecureConnection => "the connection to the server isn't secure",
        error.NotHttps => "the server sent to an address that isn't secure",
        error.Interrupted => "the connection was cut",
        error.Timeout => "the server doesn't answer",
        error.NotFound => "the server doesn't have the file",
        error.TooManyRequests => "GitHub takes no more requests from this address for now, for an hour at most",
        error.ServerFailed => "the server has a problem",
        error.BadAnswer, error.TooLarge => "the server's answer isn't the one expected",
        error.OutOfMemory, error.SystemResources, error.ConcurrencyUnavailable => "the system is out of resources",
        // Rare, and its name is what a report needs.
        else => @errorName(err),
    };
}

/// Why a file of a mod can't be used, to follow a colon.
pub fn modReason(err: anyerror) []const u8 {
    return switch (err) {
        error.NotAnArchive => "it isn't a mod archive",
        error.WrongSize => "it is cut short, or isn't whole",
        error.BadList, error.Damaged => "it is damaged",
        error.BadName => "it has a file whose name isn't allowed",
        error.ListTooLong, error.TooManyFiles => "there are too many files",
        error.TooLarge => "it is too large",
        else => reason(err),
    };
}

/// Why something of a mod repository can't be fetched, to follow a colon.
pub fn repositoryReason(err: anyerror) []const u8 {
    return switch (err) {
        error.NewerCatalogue => "it is in a newer form than this launcher reads. Update the launcher",
        error.NotCatalogue => "it isn't a list of mods",
        error.OwnComputer => "its address is on this computer, and only a repository on this computer may use such an address",
        error.WrongLength => "it isn't the size that the repository says",
        error.TooLarge => "it is too large",
        error.NotHttps => "its address isn't one that the launcher can download from",
        error.TooManyRequests => "the server takes no more requests from this address for now",
        else => reason(err),
    };
}

/// How large `bytes` is, for the player, in thousands of bytes under a million.
pub fn smallSize(arena: Allocator, bytes: u64) Allocator.Error![]const u8 {
    if (bytes >= 1_000_000) return size(arena, bytes);
    return std.fmt.allocPrint(arena, "{d} KB", .{(bytes + 999) / 1000});
}

test smallSize {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_]struct { u64, []const u8 }{ .{ 0, "0 KB" }, .{ 1, "1 KB" }, .{ 4363, "5 KB" }, .{ 1_000_000, "1 MB" } }) |example| {
        try std.testing.expectEqualStrings(example[1], try smallSize(arena.allocator(), example[0]));
    }
}

/// How large `bytes` is, for the player: in millions of bytes, and from a billion in billions.
pub fn size(arena: Allocator, bytes: u64) Allocator.Error![]const u8 {
    const million = 1_000_000;
    // Below, the rounding would give 1000 MB.
    if (bytes >= 999 * million + million / 2) {
        return std.fmt.allocPrint(arena, "{d:.1} GB", .{@as(f64, @floatFromInt(bytes)) / (1000 * million)});
    }
    return std.fmt.allocPrint(arena, "{d} MB", .{(bytes + million / 2) / million});
}

test size {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_]struct { u64, []const u8 }{
        .{ 0, "0 MB" },
        .{ 12_345_678, "12 MB" },
        .{ 999_400_000, "999 MB" },
        .{ 999_600_000, "1.0 GB" },
        .{ 1_234_567_890, "1.2 GB" },
    }) |example| try std.testing.expectEqualStrings(example[1], try size(arena.allocator(), example[0]));
}

/// `template` with each `{name}` in it replaced by the field of `values` of that name, a string.
/// A name `values` doesn't have stays as it is.
pub fn fill(arena: Allocator, template: []const u8, values: anytype) Allocator.Error![]const u8 {
    var filled: std.ArrayList(u8) = .empty;
    var rest = template;
    while (std.mem.findScalar(u8, rest, '{')) |open| {
        const close = std.mem.findScalarPos(u8, rest, open, '}') orelse break;
        try filled.appendSlice(arena, rest[0..open]);
        const name = rest[open + 1 .. close];
        const value: ?[]const u8 = inline for (comptime std.meta.fieldNames(@TypeOf(values))) |field| {
            if (std.mem.eql(u8, field, name)) break @field(values, field);
        } else null;
        try filled.appendSlice(arena, value orelse rest[open .. close + 1]);
        rest = rest[close + 1 ..];
    }
    try filled.appendSlice(arena, rest);
    return filled.items;
}

test fill {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("Version 1.2", try fill(arena.allocator(), "Version {version}", .{ .version = "1.2" }));
    try std.testing.expectEqualStrings("b, then a.", try fill(arena.allocator(), "{second}, then {first}.", .{ .first = "a", .second = "b" }));
    // A value isn't read for places itself, and what isn't a place stays.
    try std.testing.expectEqualStrings("{b} {other} {", try fill(arena.allocator(), "{a} {other} {", .{ .a = "{b}", .b = "no" }));
}
