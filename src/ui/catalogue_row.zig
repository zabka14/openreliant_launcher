//! A row of the catalogue of mods: the mod's picture, its name over a discreet line, and a word or two
//! at the end.

const c = @import("c");

const fonts = @import("fonts.zig");
const gui = @import("gui.zig");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

pub const Picture = struct { texture: u64, width: u32, height: u32 };

pub const Row = struct {
    /// What the row is known by.
    id: []const u8,
    picture: ?Picture,
    name: []const u8,
    detail: []const u8,
    state: []const u8,
    /// How the state stands out.
    tone: enum { quiet, news, problem } = .quiet,
    selected: bool,
};

/// Beside the words: from the picture, and to the state.
const text_gap = 12;
const end_gap = 8;
const mark_width = 2;
const pad = 8;
const picture_width = 64;
const picture_height = 48;
const height = picture_height + 2 * pad;

/// Draws the row. Nothing of it is drawn, and it can't be pressed, while it is out of sight: `seen` says
/// so.
pub fn draw(row: Row) struct { pressed: bool, seen: bool } {
    c.ImGui_PushID(gui.z(row.id));
    defer c.ImGui_PopID();
    const start = c.ImGui_GetCursorPos();
    const width = c.ImGui_GetContentRegionAvail().x;
    if (!c.ImGui_IsRectVisibleBySize(.{ .x = width, .y = gui.px(height) })) {
        c.ImGui_Dummy(.{ .x = width, .y = gui.px(height) });
        return .{ .pressed = false, .seen = false };
    }
    const pressed = c.ImGui_SelectableEx("##row", row.selected, 0, .{ .x = 0, .y = gui.px(height) });
    const end = c.ImGui_GetCursorPos();
    const from = c.ImGui_GetItemRectMin();
    const to = c.ImGui_GetItemRectMax();
    const drawing = c.ImGui_GetWindowDrawList();
    // The row starts a little out of sight.
    const left = c.ImGui_GetWindowPos().x;
    if (row.selected) c.ImDrawList_AddRectFilled(drawing, .{ .x = left, .y = from.y }, .{ .x = left + gui.px(mark_width), .y = to.y }, theme.accent);
    drawPicture(row.picture, .{ .x = start.x + gui.px(pad), .y = start.y + gui.px(pad) }, gui.px(picture_width), gui.px(picture_height));

    fonts.push(.regular, fonts.size.small);
    const small_line = c.ImGui_GetTextLineHeight();
    const state_width = c.ImGui_CalcTextSizeEx(row.state.ptr, row.state.ptr + row.state.len, false, -1).x;
    fonts.pop();
    const text_x = gui.px(pad + picture_width + text_gap);
    const top = start.y + (gui.px(height) - c.ImGui_GetTextLineHeight() - small_line) / 2;
    const state_x = width - gui.px(pad) - state_width;
    c.ImGui_PushClipRect(.{ .x = left + text_x, .y = from.y }, .{ .x = left + state_x - gui.px(end_gap), .y = to.y }, true);
    c.ImGui_SetCursorPos(.{ .x = start.x + text_x, .y = top });
    widgets.label(if (row.selected) theme.text_strong else theme.text, row.name);
    c.ImGui_SetCursorPos(.{ .x = start.x + text_x, .y = top + c.ImGui_GetTextLineHeight() });
    widgets.note(row.detail);
    c.ImGui_PopClipRect();
    c.ImGui_SetCursorPos(.{ .x = start.x + state_x, .y = start.y + (gui.px(height) - small_line) / 2 });
    fonts.push(.regular, fonts.size.small);
    widgets.label(switch (row.tone) {
        .quiet => theme.text_muted,
        .news => theme.accent_hover,
        .problem => theme.problem,
    }, row.state);
    fonts.pop();
    c.ImGui_SetCursorPos(end);
    // ImGui wants an item where the cursor was put.
    c.ImGui_Dummy(.{ .x = 0, .y = 0 });
    return .{ .pressed = pressed, .seen = true };
}

/// Draws `picture` in the middle of a frame, or the frame alone.
fn drawPicture(picture: ?Picture, at: c.ImVec2, width: f32, tall: f32) void {
    c.ImGui_SetCursorPos(at);
    const corner = c.ImGui_GetCursorScreenPos();
    c.ImDrawList_AddRectFilled(c.ImGui_GetWindowDrawList(), corner, .{ .x = corner.x + width, .y = corner.y + tall }, theme.panel);
    const shown = picture orelse return;
    const size = fit(shown, width, tall);
    c.ImGui_SetCursorPos(.{ .x = at.x + (width - size.x) / 2, .y = at.y + (tall - size.y) / 2 });
    c.ImGui_Image(.{ ._TexData = null, ._TexID = shown.texture }, size);
}

/// The size of `picture` in `width` by `tall`, with its sides in proportion.
pub fn fit(picture: Picture, width: f32, tall: f32) c.ImVec2 {
    const own_width: f32 = @floatFromInt(picture.width);
    const own_height: f32 = @floatFromInt(picture.height);
    const scale = @min(width / own_width, tall / own_height);
    return .{ .x = @max(1, own_width * scale), .y = @max(1, own_height * scale) };
}

test fit {
    const testing = @import("std").testing;
    try testing.expectEqual(c.ImVec2{ .x = 64, .y = 48 }, fit(.{ .texture = 0, .width = 320, .height = 240 }, 64, 48));
    try testing.expectEqual(c.ImVec2{ .x = 64, .y = 1 }, fit(.{ .texture = 0, .width = 16384, .height = 1 }, 64, 48));
}
