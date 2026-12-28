//! The install while it runs, and how it ended: its steps or its log, and what comes next. The player
//! can leave it, and come back from the home screen.

const std = @import("std");

const Game = @import("../core/game.zig").Game;
const driveWords = @import("../core/discs.zig").driveWords;
const Launcher = @import("../core/launcher.zig").Launcher;
const Flow = @import("../core/flow.zig").Flow;
const Problem = @import("../core/problem.zig").Problem;
const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const theme = @import("../ui/theme.zig");
const pages = @import("../ui/page.zig");
const Page = pages.Page;
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

const texts = strings.installing;

pub const Installing = struct {
    /// Whether it shows the log in place of the steps.
    log: bool = false,

    pub fn draw(screen: *Installing, view: *View) void {
        const launcher = view.launcher;
        // Another page once it is over, so that the keyboard is on what comes next.
        if (launcher.installing) |installing| if (installing.flow.phase.isEnd()) {
            pages.shown = "##installed";
        };
        const page: Page = .begin(.full);
        defer page.end();
        const installing = if (launcher.installing) |*installing| installing else {
            view.go = .home;
            return;
        };
        const flow = &installing.flow;
        {
            page.open(.title);
            defer page.close();
            widgets.title(gui.fill(if (installing.completes) strings.complete.title else strings.install.title, .{ .game = launcher.game.name }));
        }
        {
            page.open(.text);
            defer page.close();
            drawPhase(launcher, installing);
            if (flow.phase == .done and !installing.completes) drawShortcut(view);
        }
        {
            page.open(.content);
            defer page.close();
            if (screen.log) widgets.lines(flow.lines.items) else for (flow.steps, 0..) |step, index| {
                const mark = flow.markOf(index);
                const state, const color = switch (mark) {
                    .ahead => .{ "", theme.text_off },
                    .runs => .{ if (launcher.awaited() == null) texts.runs else texts.waits, theme.text_strong },
                    .stopped => .{ texts.stopped, theme.problem },
                    .passed => .{ texts.passed, theme.text_muted },
                    .over => .{ texts.over, theme.text_muted },
                };
                widgets.step(step.label, state, color);
            }
        }
        {
            page.open(.progress);
            defer page.close();
            if (!flow.phase.isEnd()) drawProgress(installing);
        }
        {
            page.open(.buttons);
            defer page.close();
            switch (flow.phase) {
                .done => if (widgets.button(strings.common.play, .{ .kind = .main, .enabled = launcher.canPlay() })) {
                    view.play = true;
                    view.go = .home;
                },
                // What it was given may be what is wrong, so the player sees it first.
                .failed, .canceled => if (installing.completes) {
                    if (widgets.button(texts.again, .{ .kind = .main, .enabled = launcher.canPick() })) view.go = .complete;
                } else {
                    const canceled = installing.flow.phase == .canceled;
                    const words = if (canceled) strings.actions.resume_install else texts.again;
                    if (widgets.button(words, .{ .kind = .main, .enabled = launcher.canResume(installing.id) })) {
                        view.resume_install = .{ .id = installing.id, .starts = canceled };
                    }
                },
                .waiting => |medium| if (launcher.awaited() != null) {
                    if (widgets.button(gui.fill(strings.drives.without, .{ .medium = launcher.game.media[medium].name }), .{})) view.install_without = true;
                },
                .running => {},
            }
            if (widgets.button(strings.common.back, .{})) view.go = .home;
            // Not first, where a second click would resume the install.
            if (!flow.phase.isEnd()) drawCancel(view, installing);
            if (widgets.button(if (screen.log) texts.show_steps else texts.show_log, .{})) screen.log = !screen.log;
            if (flow.log) |path| if (widgets.button(strings.home.open_log, .{})) {
                view.open = .{ .file = path };
            };
        }
    }

    fn drawPhase(launcher: *const Launcher, installing: *const Launcher.Installing) void {
        const game = launcher.game;
        const flow = &installing.flow;
        switch (flow.phase) {
            .running => widgets.text(if (installing.job.isCanceled())
                strings.home.canceling
            else
                gui.fill(runningWords(installing), .{ .game = game.name, .folder = installing.folder })),
            .waiting => |medium| if (launcher.awaited() == null) widgets.text(strings.home.canceling) else {
                widgets.text(gui.fill(strings.drives.insert, .{ .medium = game.media[medium].name }));
                // Such as the disc before, or one that can't be read.
                for (launcher.drives.found orelse &.{}) |drive| {
                    const words = driveWords(gui.frameArena(), game, drive) catch @panic("out of memory");
                    const line = gui.fill(texts.file, .{ .step = gui.fill(strings.drives.drive, .{ .drive = drive.path }), .file = words });
                    if (drive.found == .unreadable) widgets.problem(line) else widgets.note(line);
                }
            },
            .done => {
                widgets.text(gui.fill(if (installing.completes) strings.complete.done else texts.done, .{ .game = game.name, .folder = installing.folder }));
                for (flow.warnings.items) |warning| switch (warning) {
                    .without_medium => |medium| widgets.text(gui.fill(texts.without, .{ .medium = game.media[medium].name })),
                    .without_translation => |failure| drawFailure(game, .{ .translation_refused = failure }, failure.said),
                };
                // Such as a log that didn't open. The home screen shows why the translation was refused.
                if (launcher.notice) |notice| if (notice.kind != .translation_refused) widgets.problem(notice.text);
            },
            .failed => |failure| {
                drawFailure(game, if (installing.completes) .{ .completion_failed = failure } else .{ .install_failed = failure }, failure.said);
                if (installing.completes) widgets.text(gui.fill(strings.complete.kept, .{ .game = game.name }));
            },
            .canceled => widgets.text(gui.fill(if (installing.completes) strings.complete.canceled else texts.canceled, .{ .game = game.name })),
        }
    }
};

/// The box for the shortcut on the desktop, where the program can make one, and what stopped it.
fn drawShortcut(view: *View) void {
    const shortcut = &view.launcher.shortcut;
    if (!shortcut.offered()) return;
    if (widgets.checkbox(strings.shortcut.make, shortcut.made != null)) |on| view.set_shortcut = on;
    if (shortcut.problem) |problem| widgets.problem(switch (problem) {
        .no_desktop => strings.shortcut.no_desktop,
        .name_taken => strings.shortcut.name_taken,
        .unwritable => strings.shortcut.unwritable,
    });
}

fn drawFailure(game: *const Game, problem: Problem, said: ?[]const u8) void {
    widgets.problem(problem.words(gui.frameArena(), game) catch @panic("out of memory"));
    if (said) |words| widgets.text(gui.fill(texts.said, .{ .engine = game.engine.name, .text = words }));
}

/// What the launcher is doing, with places for the game and the folder.
pub fn runningWords(installing: *const Launcher.Installing) []const u8 {
    return if (installing.completes) strings.complete.running else texts.running;
}

/// The button that stops the install. The home screen has it too.
pub fn drawCancel(view: *View, installing: *const Launcher.Installing) void {
    if (widgets.button(texts.cancel, .{ .enabled = !installing.job.isCanceled() })) view.cancel_install = true;
}

/// How far the step that runs is. The home screen shows it too.
pub fn drawProgress(installing: *const Launcher.Installing) void {
    const flow = &installing.flow;
    if (flow.step >= flow.steps.len) return widgets.progress(0, "");
    const step = flow.steps[flow.step].label;
    const progress = flow.progress orelse {
        // Without a size to go by, the last file tells that it goes on.
        const line = if (flow.phase == .waiting) null else flow.lastLine();
        return widgets.progress(0, if (line) |file| gui.fill(texts.file, .{ .step = step, .file = trim(file) }) else step);
    };
    widgets.progress(flow.fraction() orelse 0, gui.fill(texts.progress, .{
        .step = step,
        .done = gui.size(progress.done),
        .total = gui.size(progress.total),
    }));
}

fn trim(line: []const u8) []const u8 {
    return std.mem.trim(u8, line, " ");
}
