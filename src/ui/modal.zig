//! A question over the screen, which waits for its answer before anything else can be used.
//!
//! ```zig
//! if (!modal.begin("##question", asked)) return;
//! defer modal.end();
//! widgets.heading(...);
//! ```

const c = @import("c");

const gui = @import("gui.zig");

const width = 520;

/// Opens the question `id` when `wanted`, and closes it when not. What follows, up to `end`, is in it
/// when this returns true. It is as high as its words need.
pub fn begin(id: [:0]const u8, wanted: bool) bool {
    if (wanted and !c.ImGui_IsPopupOpen(id, 0)) _ = c.ImGui_OpenPopup(id, 0);
    const viewport = c.ImGui_GetMainViewport();
    c.ImGui_SetNextWindowPosEx(c.ImGuiViewport_GetCenter(viewport), 0, .{ .x = 0.5, .y = 0.5 });
    c.ImGui_SetNextWindowSize(.{ .x = @min(gui.px(width), viewport.*.Size.x), .y = 0 }, 0);
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, .{ .x = gui.px(24), .y = gui.px(24) });
    defer c.ImGui_PopStyleVar();
    if (!c.ImGui_BeginPopupModal(id, null, c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoSavedSettings)) return false;
    if (wanted) return true;
    c.ImGui_CloseCurrentPopup();
    c.ImGui_EndPopup();
    return false;
}

pub fn end() void {
    c.ImGui_EndPopup();
}

/// Whether the player went back with the keyboard.
pub fn escaped() bool {
    return c.ImGui_IsKeyPressed(c.ImGuiKey_Escape);
}

/// The room between the words and the buttons.
pub fn gap() void {
    c.ImGui_Dummy(.{ .x = 0, .y = gui.px(8) });
}
