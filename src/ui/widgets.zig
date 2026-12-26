//! The controls the screens are made of. Each takes its words from the screen.

const c = @import("c");

const fonts = @import("fonts.zig");
const gui = @import("gui.zig");
const theme = @import("theme.zig");

/// The screen's title.
pub fn title(words: []const u8) void {
    fonts.push(.semibold, fonts.size.title);
    defer fonts.pop();
    label(theme.text_strong, words);
}

/// Text that wraps at the slot's width.
pub fn text(words: []const u8) void {
    c.ImGui_PushTextWrapPos(0);
    defer c.ImGui_PopTextWrapPos();
    label(theme.text_muted, words);
}

/// A discreet line, such as a version.
pub fn note(words: []const u8) void {
    fonts.push(.regular, fonts.size.small);
    defer fonts.pop();
    label(theme.text_off, words);
}

fn label(color: theme.Color, words: []const u8) void {
    c.ImGui_PushStyleColor(c.ImGuiCol_Text, color);
    defer c.ImGui_PopStyleColor();
    c.ImGui_TextUnformattedEx(words.ptr, words.ptr + words.len);
}

pub const ButtonKind = enum {
    /// The one action the screen is for.
    main,
    other,
};

pub const ButtonOptions = struct {
    kind: ButtonKind = .other,
    enabled: bool = true,
};

/// A button, and whether the player pressed it. Buttons drawn one after the other stand side by
/// side in the slot.
pub fn button(words: []const u8, options: ButtonOptions) bool {
    c.ImGui_BeginDisabled(!options.enabled);
    defer c.ImGui_EndDisabled();
    const colored = options.kind == .main and options.enabled;
    if (colored) {
        c.ImGui_PushStyleColor(c.ImGuiCol_Button, theme.accent);
        c.ImGui_PushStyleColor(c.ImGuiCol_ButtonHovered, theme.accent_hover);
        c.ImGui_PushStyleColor(c.ImGuiCol_ButtonActive, theme.accent_pressed);
        c.ImGui_PushStyleColor(c.ImGuiCol_Text, theme.on_accent);
    }
    defer if (colored) c.ImGui_PopStyleColorEx(4);
    const width: f32 = if (options.kind == .main) gui.px(160) else 0;
    const pressed = c.ImGui_ButtonEx(gui.z(words), .{ .x = width, .y = gui.px(44) });
    c.ImGui_SameLine();
    return pressed;
}
