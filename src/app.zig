//! The launcher's window: its current screen, and what the screens ask for. It puts the parts
//! together: it gives the screens what the core knows, and does with the core and the platform what
//! they ask for.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Instance = @import("core/instance.zig").Instance;
const Launcher = @import("core/launcher.zig").Launcher;
const ModCatalogue = @import("core/mod_catalogue.zig").ModCatalogue;
const png = @import("core/png.zig");
const looks = @import("core/look.zig");
const Sound = @import("core/wave.zig").Sound;
const dialogs = @import("platform/dialog.zig");
const open = @import("platform/open.zig");
const sound = @import("platform/sound.zig");
const Window = @import("platform/window.zig").Window;
const beside = @import("screens/beside.zig");
const confirm = @import("screens/confirm.zig");
const screens = @import("screens/screens.zig");
const Screen = screens.Screen;
const views = @import("screens/view.zig");
const gui = @import("ui/gui.zig");
const skin = @import("ui/skin.zig");

pub const App = struct {
    launcher: *Launcher,
    window: *Window,
    /// Null when the launcher has no data folder to itself.
    instance: ?*Instance = null,
    version: []const u8,
    dialog: dialogs.Dialog,
    /// What the open dialog is for.
    picking: views.Pick.What = .game_folder,
    screens: screens.Screens = .{},
    screen: Screen = .home,
    /// Whether the player is asked if the launcher may close.
    closing: bool = false,
    /// Whether the player was told that the install waits for a disc.
    asked: bool = false,
    /// The picture of the mod shown, as the window has it, and the number the list gives it.
    picture: ?Shown = null,
    /// Those of the mods of the catalogue, at the places that it keeps them.
    thumbnails: [ModCatalogue.most_pictures]?Shown = @splat(null),
    /// The pictures of the look, as the window has them, and the number of that look.
    dress: Dress = .{},
    player: sound.Player = .{},

    const Shown = struct { number: u32, shown: ?views.Picture };

    const Dress = struct {
        /// 0 for none.
        number: u32 = 0,
        backgrounds: std.EnumArray(looks.Scene, ?skin.Texture) = .initFill(null),
        button: ?skin.Button = null,
    };

    /// Takes in what happened since the last frame, even when there is no frame to draw.
    pub fn update(app: *App) Allocator.Error!void {
        if (app.dialog.take()) |result| switch (result) {
            .chosen => |path| try app.picked(path),
            .canceled => {},
            .failed => |why| try app.launcher.report(.{ .no_dialog = why }),
        };
        app.launcher.preparing = app.screen == .install or app.screen == .options;
        app.launcher.adding = app.screen == .complete;
        try app.launcher.update();
        const asks = app.launcher.awaited() != null;
        if (asks and !app.asked) {
            app.screen = .installing;
            app.window.callAttention();
        }
        app.asked = asks;
        if (app.launcher.takeTurn()) |turn| switch (turn) {
            .started => switch (app.launcher.preferences().while_playing) {
                .stay => {},
                .minimize => app.window.stepAside(),
                .close => app.window.goAway(),
            },
            // The player who opened the launcher again meanwhile has its window back, and keeps it.
            .ended => if (app.window.away and app.launcher.notice == null) {
                app.window.close_asked = true;
            } else app.window.comeBack(),
        };
        if (app.instance) |instance| if (instance.called()) app.window.show();
        // Mods come and go in the system's own windows.
        if (app.window.takeReturn() and (app.screen == .mods or app.screen == .catalogue or app.launcher.namesMods())) try app.launcher.readMods();
        const unfinished = app.launcher.unfinished() != null;
        if (app.window.close_asked and unfinished) {
            app.window.close_asked = false;
            app.closing = true;
            // It may be minimised, and the question unseen.
            app.window.show();
        }
        // The changes to the mods are asked about once nothing would stop halfway.
        if (app.window.close_asked and !app.launcher.askClose()) {
            app.window.close_asked = false;
            app.window.show();
        }
        // What the question was about is over.
        if (!unfinished) app.closing = false;
    }

    /// Does what the last dialog was for with `path`, which the player chose.
    fn picked(app: *App, path: []const u8) Allocator.Error!void {
        switch (app.picking) {
            .game_folder => try app.launcher.pickFolder(path),
            .engine_file => try app.launcher.pickEngine(path),
            .game_setting => |setting| try app.launcher.setGame(.{ .set = .{ .setting = setting, .value = .{ .path = path } } }),
            .moved_folder => try app.launcher.locate(path),
            .copy_folder => try app.launcher.copyTo(path),
            .duplicate_folder => try app.launcher.duplicate(path),
            .install_folder => try app.launcher.pickDestination(path),
            .mod => try app.launcher.addMod(&.{path}),
            .disc => |index| try app.launcher.pickDisc(index, path),
            .added_disc => |index| try app.launcher.pickAddedDisc(index, path),
            .added_translation => try app.launcher.completion.giveTranslation(path),
            .install_option => |index| try app.launcher.setOption(index, .{ .path = path }),
        }
    }

    /// Draws the current screen, then does what it asked for.
    pub fn frame(app: *App) Allocator.Error!void {
        app.wearLook();
        defer app.playSounds();
        if (app.closing) if (app.launcher.unfinished()) |unfinished| {
            const answer = confirm.closing(app.launcher, unfinished) orelse return;
            app.closing = false;
            // The changes to the mods are the next question.
            if (answer == .confirm) app.window.close_asked = app.launcher.askClose();
            return;
        };
        if (app.launcher.beside != null) {
            switch (beside.draw(app.launcher) orelse return) {
                .manage => try app.launcher.manageEngine(),
                .use => try app.launcher.useBeside(),
            }
            return;
        }
        if (app.screen == .install) try app.launcher.proposeDestination();
        const dropped = app.window.takeDrop();
        var view: views.View = .{
            .launcher = app.launcher,
            .version = app.version,
            .drop = if (dropped) |drop| .{ .x = drop.x, .y = drop.y } else null,
            .machine = .{ .sizes = app.window.display().sizes, .hdr = app.window.display().hdr },
        };
        if (app.screen == .mods) view.picture = app.modPicture();
        if (app.screen == .catalogue) view.thumbnails = try app.modThumbnails();
        app.screens.draw(if (app.launcher.starting != null) .starting else app.screen, &view);
        // First, so that a problem with what the player asks for instead is told.
        if (view.dismiss) app.launcher.dismiss();
        if (view.go) |screen| {
            // The file may have changed since the launcher read it.
            if (screen == .settings or screen == .repositories) try app.launcher.readGameSettings();
            if (screen == .mods or screen == .catalogue) try app.launcher.readMods();
            if (screen == .catalogue) try app.launcher.openCatalogue();
            if (screen == .install) try app.launcher.refreshDestination();
            // The options are a part of the install.
            if (screen == .install and app.screen != .options) app.screens.install.source = view.source;
            // An install waits on its own screen.
            if (app.screen == .install) app.launcher.stopWaiting();
            app.screen = screen;
        }
        if (view.mods) |action| try app.changeMods(action, if (dropped) |drop| drop.paths else &.{});
        // The places are those of the catalogue that was drawn, which reading it doesn't change at once.
        if (app.screen == .catalogue) try app.launcher.showPictures(view.pictured.items);
        if (view.catalogue) |action| switch (action) {
            // Not for a picture of the screen, which asks nothing of the network.
            .open => if (app.launcher.begun) try app.launcher.openCatalogue(),
            .read => try app.launcher.readCatalogue(),
            .stop => try app.launcher.cancelCatalogue(),
            .choose => |id| try app.launcher.catalogue.choose(id),
            .install => |id| try app.launcher.getMod(id),
            .update_all => try app.launcher.updateMods(),
        };
        if (view.repositories) |edit| try app.launcher.setRepositories(edit);
        if (view.answer) |answer| {
            try app.launcher.decide(answer);
            if (app.launcher.close_agreed) app.window.close_asked = true;
        }
        if (view.resume_install) |what| if (app.launcher.canResume(what.id)) {
            try app.launcher.resumeInstall(what.id, what.starts);
            // It shows what the install needs, and gives way to the install once that starts.
            app.screen = .install;
        };
        // The player went elsewhere.
        if (app.screen != .install) app.launcher.resuming = null;
        if (view.set) |wish| try app.launcher.setGame(wish);
        if (view.set_preference) |change| try app.launcher.setPreference(change.name, change.value);
        if (view.set_launch_option) |change| try app.launcher.setLaunchOption(change.option, change.value);
        if (view.close_listing) app.launcher.closeListing();
        if (view.list) |what| try app.launcher.startListing(what);
        if (view.play) try app.launcher.play();
        if (view.start_now) try app.launcher.startNow();
        if (view.cancel_start) app.launcher.cancelStart();
        if (view.look_for_launcher) try app.launcher.lookForLauncher();
        if (view.download) try app.launcher.download();
        if (view.update_engine) try app.launcher.updateEngine();
        if (view.look_for_updates) try app.launcher.lookForUpdates();
        if (view.use_engine) |id| try app.launcher.useVersion(id);
        if (view.manage_engine) try app.launcher.manageEngine();
        if (view.stay_on) |version| try app.launcher.stayOn(version);
        if (view.install_with) |choice| try app.launcher.installWith(switch (choice) {
            .follow => null,
            .stay => |version| version,
        });
        if (view.go_back) try app.launcher.goBack();
        if (view.remove_engine) |remove| try app.launcher.removeEngine(remove.id, remove.confirmed);
        if (view.cancel_download) app.launcher.cancelDownload();
        if (view.cancel_check) app.launcher.cancelCheck();
        if (view.cancel_removal) app.launcher.cancelRemoval();
        if (view.pick) |pick| try app.openDialog(pick);
        if (view.drop_disc) |first| if (dropped) |drop| {
            const count = app.launcher.discs.game.media.len;
            for (drop.paths[0..@min(count, drop.paths.len)], first..) |path, index| try app.launcher.pickDisc(index % count, path);
        };
        if (view.drop_added) |first| if (dropped) |drop| {
            const count = app.launcher.completion.discs.game.media.len;
            for (drop.paths[0..@min(count, drop.paths.len)], first..) |path, index| try app.launcher.pickAddedDisc(index % count, path);
        };
        if (view.set_text) |text| try app.launcher.setText(text);
        if (view.clear_translation) try app.launcher.completion.giveTranslation("");
        if (view.complete) try app.launcher.complete();
        if (view.clear_disc) |index| app.launcher.clearDisc(index);
        if (view.take_drive) |index| try app.launcher.takeDrive(index);
        if (view.install_without) try app.launcher.answerInstall(.without);
        if (view.add_from_disc) |index| try app.launcher.addFromDisc(index);
        if (view.set_option) |change| try app.launcher.setOption(change.index, change.value);
        if (view.install) try app.launcher.install();
        if (view.stop_waiting) app.launcher.stopWaiting();
        if (view.add_from_destination) try app.launcher.addFromDestination();
        if (view.cancel_install) app.launcher.cancelInstall();
        if (view.cancel_copy) app.launcher.cancelCopy();
        if (view.cancel_delete) app.launcher.cancelDelete();
        // An open dialog may be for the installation shown, so that one stays.
        if (!app.dialog.isOpen()) {
            if (view.select) |id| try app.launcher.select(id);
            if (view.remove) if (app.launcher.installation()) |installation| try app.launcher.remove(installation.id);
            if (view.delete) if (app.launcher.installation()) |installation| try app.launcher.delete(installation.id);
        }
        if (view.rename) |name| if (app.launcher.installation()) |installation| try app.launcher.rename(installation.id, name);
        if (view.open) |what| {
            const arena = gui.frameArena();
            // A copy, since it may be the notice's, which the report takes the place of.
            const name = try arena.dupe(u8, switch (what) {
                inline else => |name| name,
            });
            const failed = switch (what) {
                .file => try open.file(arena, name),
                .folder => try open.folder(arena, name),
                .page => try open.page(arena, name),
            };
            if (failed) |why| try app.launcher.report(.{ .not_opened = .{ .what = name, .why = why } });
        }
    }

    fn changeMods(app: *App, action: views.ModAction, dropped: []const []const u8) Allocator.Error!void {
        switch (action) {
            .read => return app.launcher.readMods(),
            .add_dropped => return if (dropped.len > 0) app.launcher.addMod(dropped),
            .remove => |remove| return app.launcher.removeMod(remove.name, remove.saved),
            .answer => |replace| return app.launcher.answerMod(replace),
            .stop => return app.launcher.cancelMod(),
            else => {},
        }
        const list = app.launcher.mods() orelse return;
        switch (action) {
            .read, .add_dropped, .remove, .answer, .stop => unreachable,
            .choose => |name| try list.choose(name),
            .toggle => |name| try list.toggle(name),
            .move => |move| try list.moveTo(move.name, move.to),
            .apply => try app.launcher.applyMods(),
            .cancel => try list.cancel(),
        }
    }

    /// Has the screen drawn with the look that the player has, or with the neutral one.
    fn wearLook(app: *App) void {
        const look = app.launcher.look();
        const number = if (look != null) app.launcher.wardrobe.number else 0;
        if (app.dress.number != number) {
            app.dropLook();
            app.dress.number = number;
            if (look) |worn| {
                for (std.enums.values(looks.Scene)) |scene| {
                    const background = worn.backgrounds.get(scene) orelse continue;
                    app.dress.backgrounds.set(scene, app.makeTexture(background.picture.width, background.picture.height, background.picture.rgba));
                }
                if (worn.button) |button| if (app.makeTexture(button.width, button.height, button.rgba)) |texture| {
                    app.dress.button = .{ .texture = texture, .veil = skin.veilFor(button.rgba) };
                };
            }
        }
        const worn = look orelse return skin.wear(null, null);
        const scene = app.sceneShown();
        const background: ?skin.Background = if (app.dress.backgrounds.get(scene)) |texture|
            .{ .texture = texture, .placement = worn.backgrounds.get(scene).?.placement }
        else
            null;
        skin.wear(background, app.dress.button);
    }

    fn makeTexture(app: *App, width: u32, height: u32, rgba: []const u8) ?skin.Texture {
        const texture = app.window.makeTexture(width, height, rgba) orelse return null;
        return .{ .id = @intFromPtr(texture), .width = width, .height = height };
    }

    fn dropLook(app: *App) void {
        for (&app.dress.backgrounds.values) |given| if (given) |texture| app.window.dropTexture(@ptrFromInt(@as(usize, @intCast(texture.id))));
        if (app.dress.button) |button| app.window.dropTexture(@ptrFromInt(@as(usize, @intCast(button.texture.id))));
        app.dress = .{};
    }

    /// What the current screen is for a look.
    fn sceneShown(app: *const App) looks.Scene {
        return switch (app.screen) {
            .home => .home,
            .install, .options, .complete => .prepare,
            .installing => if (app.launcher.installing) |installing| if (installing.flow.phase == .done) .installed else .installing else .other,
            // The countdown before the game starts stands in for the home screen.
            .starting => .home,
            .versions, .settings, .library, .mods, .catalogue, .repositories, .preferences, .about, .launch_options, .listing => .other,
        };
    }

    /// Plays the look's sounds: a click for each button, and its music for as long as an install runs.
    fn playSounds(app: *App) void {
        const pressed = skin.takePress();
        const look = app.launcher.look() orelse return app.player.stopMusic();
        if (pressed) if (look.click) |click| app.player.play(soundOf(click));
        const music = look.music orelse return app.player.stopMusic();
        if (app.launcher.installRuns()) app.player.playMusic(soundOf(music)) else app.player.stopMusic();
    }

    fn soundOf(given: Sound) sound.Sound {
        return .{ .rate = given.rate, .channels = given.channels, .bits = given.bits, .samples = given.samples };
    }

    /// The picture of the mod the player looks at, given to the window when it changed.
    fn modPicture(app: *App) ?views.Picture {
        const list = app.launcher.mods() orelse return null;
        return app.keepPicture(&app.picture, list.picture_number, list.picture);
    }

    /// The pictures of the mods of the catalogue that are there.
    fn modThumbnails(app: *App) Allocator.Error![]const views.Thumbnail {
        var all: std.ArrayList(views.Thumbnail) = .empty;
        for (&app.thumbnails, &app.launcher.catalogue.pictures) |*kept, picture| {
            const shown = app.keepPicture(kept, picture.number, picture.picture) orelse continue;
            try all.append(gui.frameArena(), .{ .place = picture.entry.?, .picture = shown });
        }
        return all.items;
    }

    /// `picture` as the window has it in `kept`, given to the window again when its number changed.
    fn keepPicture(app: *App, kept: *?Shown, number: u32, picture: ?png.Picture) ?views.Picture {
        if (kept.*) |known| {
            if (known.number == number) return known.shown;
            if (known.shown) |old| app.window.dropTexture(@ptrFromInt(@as(usize, @intCast(old.texture))));
        }
        const shown: ?views.Picture = if (picture) |given| if (app.window.makeTexture(given.width, given.height, given.rgba)) |made|
            .{ .texture = @intFromPtr(made), .width = given.width, .height = given.height }
        else
            null else null;
        kept.* = .{ .number = number, .shown = shown };
        return shown;
    }

    /// Whether nothing is being read that the screen shows.
    pub fn isSettled(app: *const App) bool {
        if (app.launcher.surveying != null) return false;
        if (app.launcher.preferences().disc_look and app.launcher.wardrobe.isReading()) return false;
        if (app.screen != .mods and app.screen != .catalogue) return true;
        if (app.launcher.mods()) |list| if (list.isBusy()) return false;
        return app.screen == .mods or !app.launcher.catalogue.isBusy();
    }

    fn openDialog(app: *App, pick: views.Pick) Allocator.Error!void {
        // The one that is open keeps its purpose.
        if (app.dialog.isOpen()) return;
        const filters = try gui.frameArena().alloc(dialogs.Filter, pick.filters.len);
        for (filters, pick.filters) |*filter, given| filter.* = .{ .name = given.name, .pattern = given.pattern };
        app.picking = pick.what;
        try app.dialog.show(app.window.handle, .{
            .kind = switch (pick.kind) {
                .folder => .folder,
                .file => .file,
            },
            .filters = filters,
            .start = pick.start,
        });
    }
};
