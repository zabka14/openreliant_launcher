//! The engine's versions on this computer: which one is in use, going back, and removing one.

const std = @import("std");

const engines = @import("../core/engines.zig");
const Launcher = @import("../core/launcher.zig").Launcher;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Slots = @import("../ui/layout.zig").Slots;
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const busy = @import("busy.zig");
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
            if (launcher.pinnedVersion()) |version| {
                widgets.text(gui.fill(strings.versions.others, .{
                    .installation = launcher.installation().?.name,
                    .engine = engine.name,
                    .version = gui.print("{f}", .{version}),
                }));
                widgets.gap();
            }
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
            switch (widgets.row(.{
                .id = installed.id,
                .label = gui.fill(strings.common.version, .{ .version = gui.print("{f}", .{installed.version}) }),
                .mark = mark(launcher, installed),
                .detail = detail(installed) orelse staying(launcher, installed),
                .buttons = &.{
                    .{ .words = strings.versions.use, .enabled = launcher.canUse(installed) },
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

    /// What sets an engine apart: the installations that follow play with it.
    fn mark(launcher: *const Launcher, installed: engines.Installed) ?[]const u8 {
        if (launcher.isFollowed(installed.id)) return strings.versions.in_use;
        if (launcher.pinnedVersion() == null) return null;
        const used = launcher.engines.inUse(installed.engine) orelse return null;
        return if (std.mem.eql(u8, used.id, installed.id)) strings.versions.followed else null;
    }

    /// The names of the installations that stay on the version, or null.
    fn stayingNames(launcher: *const Launcher, installed: engines.Installed) ?[]const u8 {
        const arena = gui.frameArena();
        const all = launcher.stayingOn(arena, installed.id) catch @panic("out of memory");
        if (all.len == 0) return null;
        const names = arena.alloc([]const u8, all.len) catch @panic("out of memory");
        for (names, all) |*name, installation| name.* = installation.name;
        return std.mem.join(arena, ", ", names) catch @panic("out of memory");
    }

    fn staying(launcher: *const Launcher, installed: engines.Installed) ?[]const u8 {
        return gui.fill(strings.versions.stays, .{ .installations = stayingNames(launcher, installed) orelse return null });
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
        const version = gui.print("{f}", .{installed.version});
        const names = stayingNames(launcher, installed);
        const without = if (names) |all| gui.fill(strings.versions.confirm_stays, .{ .engine = installed.engine.name, .version = version, .installations = all }) else "";
        if (names != null and !launcher.isFollowed(installed.id)) return without;
        const heir = launcher.heirOf(installed.id);
        const others = gui.fill(if (heir == null) strings.versions.confirm_last else strings.versions.confirm, .{
            .engine = installed.engine.name,
            .version = version,
            .game = launcher.game.name,
            .next = if (heir) |next| gui.print("{f}", .{next.version}) else "",
        });
        return if (names == null) others else gui.print("{s}\n{s}", .{ others, without });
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
        if (launcher.removing) |removing| if (removing.asked) {
            if (widgets.button(strings.common.cancel, .{ .enabled = !removing.job.isCanceled() })) view.cancel_removal = true;
        };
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
        if (busy.words(launcher)) |what| return what;
        if (launcher.looking != null) return texts.checking;
        if (launcher.offer()) |offer| return gui.fill(switch (offer.kind) {
            .update => strings.update.available,
            .left => strings.update.left,
            .external => strings.update.external,
        }, .{
            .engine = launcher.game.engine.name,
            .version = gui.print("{f}", .{offer.release.version}),
            .current = gui.print("{f}", .{offer.current}),
        });
        if (launcher.news.failed) |err| return gui.fill(texts.check_failed, .{ .reason = strings.reason(err) });
        if (launcher.news.answered != null and launcher.engine() != null) return texts.latest;
        return texts.about;
    }
};
