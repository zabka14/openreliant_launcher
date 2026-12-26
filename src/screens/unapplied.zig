//! The question before the player goes on without the changes they made to the mods. It is asked over
//! any screen, for as long as the launcher has it.

const std = @import("std");
const c = @import("c");

const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

const id = "##unapplied";
const width = 520;

/// Asks what the launcher has to ask, if anything. Escape goes back.
pub fn draw(view: *View) void {
    const launcher = view.launcher;
    if (launcher.question != null and !c.ImGui_IsPopupOpen(id, 0)) _ = c.ImGui_OpenPopup(id, 0);
    const viewport = c.ImGui_GetMainViewport();
    c.ImGui_SetNextWindowPosEx(c.ImGuiViewport_GetCenter(viewport), 0, .{ .x = 0.5, .y = 0.5 });
    // As high as its words need.
    c.ImGui_SetNextWindowSize(.{ .x = @min(gui.px(width), viewport.*.Size.x), .y = 0 }, 0);
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, .{ .x = gui.px(24), .y = gui.px(24) });
    defer c.ImGui_PopStyleVar();
    if (!c.ImGui_BeginPopupModal(id, null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoSavedSettings)) return;
    defer c.ImGui_EndPopup();
    const question = launcher.question orelse return c.ImGui_CloseCurrentPopup();
    widgets.heading(strings.unapplied.title);
    const changed = launcher.unapplied(gui.frameArena()) catch @panic("out of memory");
    switch (question) {
        .play => widgets.text(gui.fill(strings.unapplied.play, .{ .game = launcher.game.name })),
        .close => {
            widgets.text(strings.unapplied.close);
            for (changed) |installation| widgets.note(installation.name);
        },
    }
    const can_apply = launcher.canAnswerApply();
    if (!can_apply) widgets.problem(gui.fill(strings.unapplied.cannot, .{ .game = launcher.game.name }));
    c.ImGui_Dummy(.{ .x = 0, .y = gui.px(8) });
    if (widgets.button(strings.unapplied.apply, .{ .kind = .main, .enabled = can_apply })) view.answer = .apply;
    if (widgets.button(switch (question) {
        .play => strings.unapplied.play_without,
        .close => strings.unapplied.close_without,
    }, .{})) view.answer = .without;
    if (widgets.button(strings.common.cancel, .{}) or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) view.answer = .back;
}
