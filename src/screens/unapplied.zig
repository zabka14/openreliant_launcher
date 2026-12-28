//! The question before the player goes on without the changes they made to the mods. It is asked over
//! any screen, for as long as the launcher has it.

const std = @import("std");

const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const modal = @import("../ui/modal.zig");
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

/// Asks what the launcher has to ask, if anything. Escape goes back.
pub fn draw(view: *View) void {
    const launcher = view.launcher;
    if (!modal.begin("##unapplied", launcher.question != null)) return;
    defer modal.end();
    const question = launcher.question.?;
    widgets.heading(strings.unapplied.title);
    const changed = launcher.unapplied(gui.frameArena()) catch @panic("out of memory");
    switch (question) {
        .play => widgets.text(gui.fill(strings.unapplied.play, .{ .game = launcher.game.name })),
        .remove => widgets.text(gui.fill(strings.unapplied.remove, .{ .name = launcher.installation().?.name })),
        .close => {
            widgets.text(strings.unapplied.close);
            for (changed) |installation| widgets.note(installation.name);
        },
    }
    const can_apply = launcher.canAnswerApply();
    if (!can_apply) widgets.problem(gui.fill(strings.unapplied.cannot, .{ .game = launcher.game.name }));
    modal.gap();
    if (widgets.button(strings.unapplied.apply, .{ .kind = .main, .enabled = can_apply })) view.answer = .apply;
    if (widgets.button(switch (question) {
        .play => strings.unapplied.play_without,
        .close => strings.unapplied.close_without,
        .remove => strings.unapplied.remove_without,
    }, .{})) view.answer = .without;
    if (widgets.button(strings.common.cancel, .{}) or modal.escaped()) view.answer = .back;
}
