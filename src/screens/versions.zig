//! The engine's versions on this computer: which one is in use, going back, and removing one.

const std = @import("std");

const engines = @import("../core/engines.zig");
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Slots = @import("../ui/layout.zig").Slots;
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const progress = @import("progress.zig");
const View = @import("view.zig").View;

pub const Versions = struct {
    /// The id of the engine whose removal the player is asked to confirm. The launcher keeps the ids
    /// for as long as it runs.
    removing: ?[]const u8 = null,

    pub fn draw(screen: *Versions, view: *View) void {
        const launcher = view.launcher;
        const engine = launcher.game.engine;
        // It may be gone, or free, since the question was asked.
        const asked: ?engines.Installed = if (screen.removing) |id| if (launcher.isInUse(id)) launcher.engines.find(id) else null else null;
        if (asked == null) screen.removing = null;

        var slots: Slots = .initMany(&.{ .title, .text, .content, .buttons });
        if (launcher.getting != null) slots.insert(.progress);
        const page: Page = .begin(slots);
        defer page.end();
        {
            page.open(.title);
            defer page.close();
            widgets.title(gui.fill(strings.versions.title, .{ .engine = engine.name }));
        }
        {
            page.open(.text);
            defer page.close();
            if (asked) |installed| widgets.problem(question(launcher, installed)) else if (launcher.notice) |notice| widgets.problem(notice.text) else widgets.text(situation(launcher));
        }
        {
            page.open(.content);
            defer page.close();
            screen.drawList(view);
        }
        if (launcher.getting) |getting| {
            page.open(.progress);
            defer page.close();
            progress.drawDownload(engine.name, getting);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (asked) |installed| screen.drawAnswers(view, installed) else drawActions(view);
        }
    }

    fn drawList(screen: *Versions, view: *View) void {
        const launcher = view.launcher;
        var any = false;
        for (launcher.engines.items.items) |installed| {
            if (installed.engine != launcher.game.engine) continue;
            any = true;
            const playing = if (launcher.engine()) |engine| std.mem.eql(u8, engine.id, installed.id) else false;
            switch (widgets.row(.{
                .id = installed.id,
                .label = gui.fill(strings.common.version, .{ .version = gui.print("{f}", .{installed.version}) }),
                .mark = if (launcher.isInUse(installed.id)) strings.versions.in_use else null,
                .detail = detail(installed),
                .buttons = &.{
                    .{ .words = strings.versions.use, .enabled = !playing and installed.isUsable() and launcher.canChangeEngines() },
                    .{
                        .words = if (installed.kind == .external) strings.versions.forget else strings.versions.remove,
                        .enabled = launcher.canChangeEngines() and screen.removing == null,
                    },
                },
            }) orelse continue) {
                0 => view.use_engine = installed.id,
                else => if (launcher.isInUse(installed.id)) {
                    screen.removing = installed.id;
                } else {
                    view.remove_engine = .{ .id = installed.id, .confirmed = false };
                },
            }
        }
        if (!any) widgets.text(strings.versions.none);
    }

    /// Why an engine can't be used, or where one of the player's is.
    fn detail(installed: engines.Installed) ?[]const u8 {
        if (installed.answer) |answer| switch (answer) {
            .version => {},
            .too_old => return strings.versions.too_old,
            .stranger => return gui.fill(strings.versions.stranger, .{ .engine = installed.engine.name }),
            .unstartable => |err| return gui.fill(strings.versions.unusable, .{ .reason = strings.reason(err) }),
        };
        return switch (installed.kind) {
            .managed => null,
            .external => gui.fill(strings.versions.external, .{ .file = installed.program }),
        };
    }

    fn question(launcher: *const Launcher, installed: engines.Installed) []const u8 {
        const heir = launcher.heirOf(installed.id);
        return gui.fill(if (heir == null) strings.versions.confirm_last else strings.versions.confirm, .{
            .engine = installed.engine.name,
            .version = gui.print("{f}", .{installed.version}),
            .game = launcher.game.name,
            .next = if (heir) |next| gui.print("{f}", .{next.version}) else "",
        });
    }

    fn drawAnswers(screen: *Versions, view: *View, installed: engines.Installed) void {
        if (widgets.button(strings.versions.keep, .{ .kind = .main })) screen.removing = null;
        if (widgets.button(strings.versions.remove_anyway, .{ .enabled = view.launcher.canChangeEngines() })) {
            view.remove_engine = .{ .id = installed.id, .confirmed = true };
            screen.removing = null;
        }
    }

    fn drawActions(view: *View) void {
        const launcher = view.launcher;
        if (widgets.button(strings.common.back, .{})) view.go = .home;
        if (launcher.versionBefore()) |before| {
            const words = gui.fill(strings.versions.go_back, .{ .version = gui.print("{f}", .{before.version}) });
            if (widgets.button(words, .{ .enabled = launcher.canChangeEngines() })) view.go_back = true;
        }
        if (launcher.getting) |getting| {
            if (widgets.button(strings.home.cancel_download, .{ .enabled = !getting.job.isCanceled() })) view.cancel_download = true;
        } else if (launcher.offer()) |offer| {
            if (offer.kind != .external) {
                const words = if (offer.kind == .left) strings.update.install_left else strings.update.install;
                const version = gui.print("{f}", .{offer.release.version});
                if (widgets.button(gui.fill(words, .{ .version = version }), .{ .enabled = launcher.canUpdate() })) view.update_engine = true;
            }
        }
        if (launcher.offer()) |offer| if (offer.release.pageOf(launcher.game.engine.repository)) |page| {
            if (widgets.button(strings.update.page, .{})) view.open = .{ .page = page };
        };
        if (launcher.canLook()) {
            if (widgets.button(strings.versions.check, .{})) view.look_for_updates = true;
        }
    }

    fn situation(launcher: *const Launcher) []const u8 {
        const texts = strings.versions;
        if (launcher.gameRuns()) return gui.fill(strings.home.playing, .{ .game = launcher.game.name });
        if (launcher.removing != null) return texts.removing;
        if (launcher.looking != null) return texts.checking;
        if (launcher.offer()) |offer| return gui.fill(switch (offer.kind) {
            .update => strings.update.available,
            .left => strings.update.left,
            .external => strings.update.external,
        }, .{
            .engine = launcher.game.engine.name,
            .version = gui.print("{f}", .{offer.release.version}),
            .current = gui.print("{f}", .{launcher.engine().?.version}),
        });
        if (launcher.news.failed) |err| return gui.fill(texts.check_failed, .{ .reason = strings.reason(err) });
        if (launcher.news.answered != null and launcher.engine() != null) return texts.latest;
        return texts.about;
    }
};
