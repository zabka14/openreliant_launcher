//! A list the player picks one thing from, and a field to change a name.

const std = @import("std");
const c = @import("c");

const fonts = @import("fonts.zig");
const gui = @import("gui.zig");
const theme = @import("theme.zig");
const widgets = @import("widgets.zig");

pub const Row = struct {
    name: []const u8,
    /// A discreet line under the name.
    detail: []const u8,
    /// A word or two at the end of the row.
    state: []const u8,
    /// Whether the state is one the player has to do something about.
    alert: bool = false,
    selected: bool,
    enabled: bool = true,
};

const padding = 14;
const state_width = 120;
/// Between the name and the state.
const column_gap = 16;

/// A row across the slot, and whether the player pressed it. The names wrap, since the end of a path
/// is what tells two folders apart. The caller gives each row an id with `c.ImGui_PushID`.
pub fn row(options: Row) bool {
    const pad = gui.px(padding);
    const start = c.ImGui_GetCursorPos();
    const state_x = start.x + c.ImGui_GetContentRegionAvail().x - pad - gui.px(state_width);
    const wrap_x = state_x - gui.px(column_gap);
    const text_x = start.x + pad;
    const name_height = heightOf(options.name, fonts.size.body, wrap_x - text_x);
    const detail_height = heightOf(options.detail, fonts.size.small, wrap_x - text_x);

    c.ImGui_BeginDisabled(!options.enabled);
    defer c.ImGui_EndDisabled();
    // The rows touch, and what is drawn over them is placed exactly.
    c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_ItemSpacing, .{ .x = 0, .y = 0 });
    defer c.ImGui_PopStyleVar();
    const pressed = c.ImGui_SelectableEx("##row", options.selected, 0, .{ .x = 0, .y = name_height + detail_height + 2 * pad });
    const end = c.ImGui_GetCursorPos();
    if (options.selected) {
        const from = c.ImGui_GetItemRectMin();
        const to = c.ImGui_GetItemRectMax();
        c.ImDrawList_AddRectFilled(c.ImGui_GetWindowDrawList(), from, .{ .x = from.x + gui.px(3), .y = to.y }, theme.accent);
    }

    c.ImGui_PushTextWrapPos(wrap_x);
    c.ImGui_SetCursorPos(.{ .x = text_x, .y = start.y + pad });
    widgets.label(if (options.selected) theme.text_strong else theme.text, options.name);
    c.ImGui_SetCursorPos(.{ .x = text_x, .y = start.y + pad + name_height });
    widgets.note(options.detail);
    c.ImGui_PopTextWrapPos();
    c.ImGui_SetCursorPos(.{ .x = state_x, .y = start.y + pad });
    fonts.push(.regular, fonts.size.small);
    widgets.label(if (options.alert) theme.problem else theme.text_muted, options.state);
    fonts.pop();
    c.ImGui_SetCursorPos(end);
    // ImGui wants an item where the cursor was put.
    c.ImGui_Dummy(.{ .x = 0, .y = 0 });
    return pressed;
}

fn heightOf(words: []const u8, size: f32, width: f32) f32 {
    fonts.push(.regular, size);
    defer fonts.pop();
    return c.ImGui_CalcTextSizeEx(words.ptr, words.ptr + words.len, false, width).y;
}

/// A name while the player changes it.
pub const NameField = struct {
    buffer: [max + 1]u8,
    /// Set until the field has the keyboard.
    fresh: bool = true,

    /// The longest name, in bytes.
    const max = 255;

    pub const Event = enum { save, cancel };

    pub fn init(current: []const u8) NameField {
        var field: NameField = .{ .buffer = @splat(0) };
        const kept = current[0..fitting(current)];
        @memcpy(field.buffer[0..kept.len], kept);
        return field;
    }

    /// The name as it is typed so far.
    pub fn name(field: *const NameField) []const u8 {
        return std.mem.sliceTo(&field.buffer, 0);
    }

    /// Draws the field with its two buttons on a line. Enter saves too, and Escape cancels.
    pub fn draw(field: *NameField, save: []const u8, cancel: []const u8) ?Event {
        if (field.fresh) c.ImGui_SetKeyboardFocusHere();
        field.fresh = false;
        // The buttons take it too, or ImGui would lower them to put their words on the field's line.
        c.ImGui_PushStyleVarImVec2(c.ImGuiStyleVar_FramePadding, .{ .x = gui.px(12), .y = (gui.px(widgets.button_height) - c.ImGui_GetFontSize()) / 2 });
        defer c.ImGui_PopStyleVar();
        c.ImGui_SetNextItemWidth(gui.px(360));
        const entered = c.ImGui_InputText("##name", &field.buffer, field.buffer.len, c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_AutoSelectAll);
        c.ImGui_SameLine();
        const named = std.mem.trim(u8, field.name(), " \t").len > 0;
        const saved = widgets.button(save, .{ .enabled = named });
        const canceled = widgets.button(cancel, .{});
        if (canceled or c.ImGui_IsKeyPressed(c.ImGuiKey_Escape)) return .cancel;
        return if (saved or (entered and named)) .save else null;
    }
};

/// How many bytes of `text` a name field takes, without cutting a character.
fn fitting(text: []const u8) usize {
    if (text.len <= NameField.max) return text.len;
    var end: usize = NameField.max;
    // The bytes that go on with a character start with the bits 10.
    while (end > 0 and text[end] & 0xc0 == 0x80) end -= 1;
    return end;
}

test NameField {
    const field: NameField = .init("With mods");
    try std.testing.expectEqualStrings("With mods", field.name());
    // A name written by hand in the settings may be longer: it is cut between two characters.
    const letters: [200][2]u8 = @splat("\u{e9}".*);
    const long: NameField = .init(@ptrCast(&letters));
    try std.testing.expectEqualStrings(@ptrCast(letters[0..127]), long.name());
}
