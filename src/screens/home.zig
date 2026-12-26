//! The home screen: the game's folder, the engine, and Play.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");

const archives = @import("../core/archive.zig");
const Launcher = @import("../core/launcher.zig").Launcher;
const Action = @import("../core/state.zig").Action;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Slots = @import("../ui/layout.zig").Slots;
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const chosen_options = @import("chosen_options.zig");
const progress = @import("progress.zig");
const Add = @import("add.zig").Add;
const confirm = @import("confirm.zig");
const installing = @import("installing.zig");
const view_file = @import("view.zig");
const View = view_file.View;

/// The engine's program, or an archive of it. Programs have an extension on Windows alone.
const engine_filters: []const view_file.Pick.Filter = if (builtin.os.tag == .windows) &.{
    .{ .name = strings.files.programs, .pattern = std.mem.trimStart(u8, builtin.target.exeFileExt(), ".") ++ ";" ++ archives.extensions },
    .{ .name = strings.files.all, .pattern = "*" },
} else &.{};

pub const Home = struct {
    /// Whether the player is asked to confirm that the files of the installation shown are deleted.
    confirming: bool = false,

    pub fn draw(home: *Home, view: *View) void {
        const launcher = view.launcher;
        var slots: Slots = .initMany(&.{ .title, .text, .content, .buttons });
        if (launcher.copying != null or launcher.getting != null or launcher.installRuns()) slots.insert(.progress);
        const page: Page = .begin(slots);
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(launcher.game.name);
        }
        {
            page.open(.text);
            defer page.close();
            if (launcher.notice) |notice| {
                widgets.problem(notice.text);
            } else if (skipped(launcher)) |words| {
                widgets.problem(words);
            } else widgets.text(situation(launcher));
        }
        {
            page.open(.content);
            defer page.close();
            if (home.drawQuestion(view)) return;
            drawChoices(view);
            drawOffer(launcher);
            drawOptions(view);
            drawLauncher(view);
        }
        // An install or a copy is what the player asked for, so it comes before a download.
        if (launcher.installRuns()) {
            page.open(.progress);
            defer page.close();
            installing.drawProgress(&launcher.installing.?);
        } else if (launcher.copying) |copying| {
            page.open(.progress);
            defer page.close();
            drawProgress(copying);
        } else if (launcher.getting) |getting| {
            page.open(.progress);
            defer page.close();
            progress.drawDownload(launcher.game.engine.name, getting);
        }
        {
            page.open(.buttons);
            defer page.close();
            home.drawActions(view);
            if (launcher.notice) |notice| {
                const of_install = switch (notice.kind) {
                    .install_failed, .completion_failed, .translation_refused => true,
                    else => false,
                };
                if (of_install and launcher.installing != null) {
                    if (widgets.button(strings.home.show_install, .{})) view.go = .installing;
                }
                if (notice.log) |path| if (widgets.button(strings.home.open_log, .{})) {
                    view.open = .{ .file = path };
                };
                if (notice.report) |address| if (widgets.button(strings.home.report, .{})) {
                    view.open = .{ .page = address };
                };
            }
        }
    }

    /// The launcher's own line: its version, its screens, and a newer version of it.
    fn drawLauncher(view: *View) void {
        if (view.launcher.own.newer(view.version)) |newer| {
            const words = strings.about;
            widgets.noteBeforeLinks(gui.fill(words.available, .{ .name = strings.launcher.name, .version = gui.print("{f}", .{newer.version}) }));
            if (linkAfter(words.release_page)) view.open = .{ .page = newer.page };
        }
        widgets.noteBeforeLinks(gui.fill(strings.launcher.about, .{ .version = view.version }));
        if (linkAfter(strings.preferences.open)) view.go = .preferences;
        if (linkAfter(strings.about.open)) view.go = .about;
    }

    /// A link on the line of what was drawn before it.
    fn linkAfter(words: []const u8) bool {
        c.ImGui_SameLine();
        return widgets.link(words, .{ .width = c.ImGui_GetContentRegionAvail().x });
    }

    pub fn drawProgress(copying: Launcher.Copying) void {
        const copied = copying.progress orelse return widgets.progress(0, "");
        const total: f32 = @floatFromInt(@max(1, copied.total));
        widgets.progress(@as(f32, @floatFromInt(copied.done)) / total, gui.fill(strings.home.progress, .{
            .done = gui.size(copied.done),
            .total = gui.size(copied.total),
        }));
    }

    /// Asks whether the files are deleted, in place of the rest. Returns whether it does.
    fn drawQuestion(home: *Home, view: *View) bool {
        if (!home.confirming) return false;
        home.confirming = false;
        // What is asked about may have changed since.
        const installation = view.launcher.installation() orelse return false;
        if (!view.launcher.canPick() or !installation.isDeletable()) return false;
        const answer = confirm.deletion(installation) orelse {
            home.confirming = true;
            return true;
        };
        if (answer == .confirm) view.delete = true;
        return true;
    }

    /// The buttons of what the installation's state offers.
    fn drawActions(home: *Home, view: *View) void {
        const launcher = view.launcher;
        if (drawCancel(view)) return;
        if (launcher.installRuns()) {
            if (widgets.button(strings.home.show_install, .{ .kind = .main })) view.go = .installing;
            installing.drawCancel(view, &launcher.installing.?);
            return;
        }
        // Without an installation, or before the launcher has looked at it, Play waits.
        const actions: []const Action = if (launcher.state()) |state| state.actions() else if (launcher.canDownload()) &.{ .play, .download_engine } else &.{.play};
        for (actions, 0..) |action, index| {
            if (action == .change_settings and launcher.game.settings == null) continue;
            if (action == .delete and !launcher.installation().?.isDeletable()) continue;
            if (action == .change_mods and launcher.game.mods == null) continue;
            const words = switch (action) {
                .play => strings.common.play,
                .change_settings => strings.actions.change_settings,
                .complete => gui.fill(strings.actions.complete, .{ .lacks = launcher.game.completion.?.lacks }),
                .resume_install => strings.actions.resume_install,
                .delete => strings.library.delete,
                .change_mods => strings.actions.change_mods,
                .locate => strings.actions.locate,
                .copy => strings.actions.copy,
                .download_engine => if (launcher.pinnedVersion()) |version|
                    gui.fill(strings.actions.get_version, .{ .version = gui.print("{f}", .{version}) })
                else
                    gui.fill(strings.actions.download_engine, .{ .engine = launcher.game.engine.name }),
                .follow_updates => strings.actions.follow_updates,
                .choose_engine => gui.fill(strings.actions.choose_engine, .{ .engine = launcher.game.engine.name }),
                .remove => strings.actions.remove,
                .open_folder => strings.actions.open_folder,
            };
            const enabled = switch (action) {
                .play => launcher.canPlay(),
                .download_engine => launcher.canDownload(),
                .open_folder, .change_settings, .change_mods => true,
                .complete, .resume_install, .delete, .locate, .copy, .follow_updates, .choose_engine, .remove => launcher.canPick(),
            };
            // An update stands next to Play.
            defer if (action == .play) drawUpdate(view);
            const main = index == 0;
            // The words for a version that is gone are long.
            const width: ?f32 = if (main and action == .download_engine and launcher.pinnedVersion() != null) 240 else null;
            if (!widgets.button(words, .{ .kind = if (main) .main else .other, .enabled = enabled, .width = width })) continue;
            const folder = if (launcher.installation()) |installed| installed.folder else null;
            switch (action) {
                .play => view.play = true,
                .change_settings => view.go = .settings,
                .complete => view.go = .complete,
                .resume_install => view.resume_install = .{ .id = launcher.installation().?.id, .starts = true },
                .delete => home.confirming = true,
                .change_mods => view.go = .mods,
                .locate => view.pick = .{ .what = .moved_folder, .kind = .folder, .start = if (folder) |path| std.fs.path.dirname(path) else null },
                .copy => view.pick = .{ .what = .copy_folder, .kind = .folder },
                .download_engine => view.download = true,
                .follow_updates => view.manage_engine = true,
                .choose_engine => view.pick = enginePick(launcher),
                .remove => view.remove = true,
                .open_folder => if (folder) |path| {
                    view.open = .{ .folder = path };
                },
            }
        }
        if (launcher.installation() == null) {
            if (widgets.button(strings.install.from_discs, .{ .enabled = launcher.canPick() })) Add.discs.ask(view);
        }
        if (widgets.button(strings.versions.open, .{})) view.go = .versions;
        if (launcher.getting) |getting| {
            if (widgets.button(strings.home.cancel_download, .{ .enabled = !getting.job.isCanceled() })) view.cancel_download = true;
        }
    }

    /// The button of a newer engine.
    fn drawUpdate(view: *View) void {
        const launcher = view.launcher;
        const offer = launcher.offer() orelse return;
        // The download has its own line. An installation that stays on its version isn't updated: the
        // versions screen has the button for the others.
        if (launcher.getting != null or launcher.pinnedVersion() != null) return;
        const words = switch (offer.kind) {
            .update => strings.update.install,
            .left => strings.update.install_left,
            .external => return,
        };
        const version = gui.print("{f}", .{offer.release.version});
        if (widgets.button(gui.fill(words, .{ .version = version }), .{ .enabled = launcher.canUpdate() })) view.update_engine = true;
    }

    /// A newer engine, and what it changes.
    fn drawOffer(launcher: *const Launcher) void {
        const offer = launcher.offer() orelse return;
        const version = gui.print("{f}", .{offer.release.version});
        if (launcher.pinnedVersion()) |pinned| {
            if (offer.kind != .left) widgets.heading(gui.fill(strings.update.stays, .{ .engine = launcher.game.engine.name, .version = version, .pinned = gui.print("{f}", .{pinned}) }));
            return;
        }
        widgets.heading(gui.fill(switch (offer.kind) {
            .update => strings.update.available,
            .left => strings.update.left,
            .external => strings.update.external,
        }, .{
            .engine = launcher.game.engine.name,
            .version = version,
            .current = gui.print("{f}", .{offer.current}),
        }));
        // The player knows what is in the one they left.
        if (offer.kind != .left) widgets.text(offer.release.notes);
    }

    fn enginePick(launcher: *const Launcher) view_file.Pick {
        return .{
            .what = .engine_file,
            .kind = .file,
            .filters = engine_filters,
            // The player has no business in the launcher's own folder.
            .start = if (launcher.engine()) |installed| if (installed.kind == .external) std.fs.path.dirname(installed.program) else null else null,
        };
    }

    fn drawChoices(view: *View) void {
        const launcher = view.launcher;
        const installation = launcher.installation();
        // A name tells something once there are several, or once the player gave one.
        const named = if (installation) |installed| launcher.library.items.items.len > 1 or !std.mem.eql(u8, installed.name, launcher.game.name) else false;
        if (widgets.choice(.{
            .label = if (named) strings.home.installation else strings.home.folder,
            .value = if (installation) |installed| if (named) installed.name else installed.folder else null,
            .none = strings.home.none,
            .detail = if (named) installation.?.folder else null,
            .button = if (installation == null) strings.common.choose else strings.common.change,
            .enabled = installation != null or launcher.canPick(),
        })) {
            if (installation == null) Add.folder.ask(view) else view.go = .library;
        }
        const engine = launcher.engine();
        const pinned = launcher.pinnedVersion();
        const version = pinned orelse if (engine) |installed| installed.version else null;
        const words = strings.home;
        if (widgets.choice(.{
            .label = launcher.game.engine.name,
            .value = if (version) |known| gui.fill(strings.common.version, .{ .version = gui.print("{f}", .{known}) }) else null,
            .wrong = pinned != null and engine == null,
            .none = words.none,
            // Where the launcher keeps its own is of no use to the player.
            .detail = if (pinned != null) (if (engine == null) words.stays_gone else words.stays) else if (engine) |installed| if (installed.kind == .external) installed.program else null else null,
            .button = if (version == null) strings.common.choose else strings.common.change,
            .enabled = launcher.canPick(),
        })) view.pick = enginePick(launcher);
        drawOtherEngines(view);
    }

    /// A link to each engine that the installation can be switched to.
    fn drawOtherEngines(view: *View) void {
        const launcher = view.launcher;
        const pinned = launcher.pinnedVersion() != null;
        const engine = launcher.engine();
        if (engine == null and !pinned) return;
        const width = c.ImGui_GetContentRegionAvail().x;
        var kept = pinned or engine.?.kind == .managed;
        var any = false;
        // Without its version, this is among the buttons.
        const asked = if (launcher.state()) |state| state == .no_version else false;
        if (pinned and !asked) {
            any = true;
            const used = launcher.engines.inUse(launcher.game.engine);
            const words = if (used) |installed| gui.fill(strings.home.follow_version, .{ .version = gui.print("{f}", .{installed.version}) }) else strings.home.follow;
            if (widgets.link(words, .{ .enabled = launcher.canPick(), .width = width })) view.manage_engine = true;
        }
        for (launcher.otherEngines(gui.frameArena()) catch @panic("out of memory")) |other| {
            any = true;
            c.ImGui_PushID(gui.z(other.id));
            defer c.ImGui_PopID();
            const version = gui.print("{f}", .{other.version});
            const words = switch (other.kind) {
                .managed => gui.fill(strings.home.use_kept, .{ .version = version }),
                .external => gui.fill(strings.home.use_own, .{
                    .version = version,
                    // The whole path is there once it plays, and on the versions screen.
                    .folder = std.fs.path.basename(std.fs.path.dirname(other.program) orelse other.program),
                }),
            };
            if (other.kind == .managed) kept = true;
            if (widgets.link(words, .{ .enabled = launcher.canChangeEngines(), .width = width })) view.use_engine = other.id;
        }
        if (!kept and launcher.getting == null) {
            any = true;
            const words = gui.fill(strings.home.manage_engine, .{ .engine = launcher.game.engine.name });
            if (widgets.link(words, .{ .enabled = launcher.canChangeEngines(), .width = width })) view.manage_engine = true;
        }
        if (any) widgets.gap();
    }

    /// The way to the launch options, and the ones Play starts with, so that none is on unnoticed.
    fn drawOptions(view: *View) void {
        const installation = view.launcher.installation() orelse return;
        if (installation.game.launch_options.len == 0) return;
        if (widgets.link(strings.launch_options.title, .{ .width = c.ImGui_GetContentRegionAvail().x })) view.go = .launch_options;
        chosen_options.draw(view.launcher);
    }

    /// The mods that the next start would go without, said before the player presses Play.
    fn skipped(launcher: *const Launcher) ?[]const u8 {
        return if (launcher.canPlay()) chosen_options.missingMods(launcher) else null;
    }

    /// Where the player is, when nothing went wrong.
    fn situation(launcher: *const Launcher) []const u8 {
        if (busy(launcher)) |words| return words;
        const installation = launcher.installation() orelse return gui.fill(strings.home.no_game, .{ .game = launcher.game.name });
        const state = launcher.state() orelse return strings.home.checking;
        if (launcher.getting) |getting| if (state == .no_engine or !state.needsCare() or (state == .no_version and getting.version != null)) return strings.home.getting;
        if (!state.needsCare()) if (launcher.mods()) |list| if (list.hasChanges()) return strings.home.mods_waiting;
        return state.words(gui.frameArena(), installation, launcher.engine()) catch @panic("out of memory");
    }
};

/// The button that stops the copy, the deletion, the mod or the archive being added that runs. Returns whether
/// one does.
pub fn drawCancel(view: *View) bool {
    if (view.launcher.copying) |copying| {
        if (widgets.button(strings.common.cancel, .{ .enabled = !copying.job.isCanceled() })) view.cancel_copy = true;
        return true;
    }
    if (view.launcher.deleting) |deleting| {
        if (widgets.button(strings.common.cancel, .{ .enabled = !deleting.job.isCanceled() })) view.cancel_delete = true;
        return true;
    }
    if (view.launcher.changing_mods) |changing| if (changing.what.canStop()) {
        if (widgets.button(strings.common.cancel, .{ .enabled = !changing.job.isCanceled() })) view.mods = .stop;
        return true;
    };
    if (view.launcher.checking) |checking| if (checking.unpacking) {
        if (widgets.button(strings.common.cancel, .{ .enabled = !checking.job.isCanceled() })) view.cancel_import = true;
        return true;
    };
    return false;
}

/// What the launcher waits for the end of, which holds back most of what the player can do. Null when
/// it waits for nothing.
pub fn busy(launcher: *const Launcher) ?[]const u8 {
    const game = launcher.game.name;
    if (launcher.gameRuns()) return gui.fill(strings.home.playing, .{ .game = game });
    if (launcher.installRuns()) {
        const running = &launcher.installing.?;
        if (running.job.isCanceled()) return strings.home.canceling;
        if (launcher.awaited()) |medium| return gui.fill(strings.drives.insert, .{ .medium = launcher.game.media[medium].name });
        return gui.fill(installing.runningWords(running), .{ .game = game, .folder = running.folder });
    }
    if (launcher.copying) |copying| {
        if (copying.job.isCanceled()) return strings.home.stopping;
        return gui.fill(strings.home.copying, .{ .game = game, .folder = copying.parent });
    }
    if (launcher.deleting) |deleting| {
        return if (deleting.job.isCanceled()) strings.home.canceling else gui.fill(strings.home.deleting, .{ .folder = deleting.folder });
    }
    if (launcher.changing_mods) |changing| {
        if (changing.job.isCanceled()) return strings.home.canceling;
        return switch (changing.what) {
            .adding => |path| gui.fill(strings.mods.adding, .{ .file = std.fs.path.basename(path) }),
            .getting => |name| if (launcher.mods_due.items.len == 0)
                gui.fill(strings.mods.downloading, .{ .name = name })
            else
                gui.fill(strings.mods.downloading_more, .{ .name = name, .count = gui.print("{d}", .{launcher.mods_due.items.len}) }),
            .removing => |name| gui.fill(strings.mods.removing, .{ .name = name }),
        };
    }
    const checking = launcher.checking orelse return null;
    if (!checking.unpacking) return strings.home.checking;
    if (checking.job.isCanceled()) return strings.home.canceling;
    return gui.fill(strings.home.importing, .{ .file = std.fs.path.basename(checking.path) });
}
