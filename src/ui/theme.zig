//! The neutral look: OpenReliant's colours on a dark ground, as its editor has them, and Dear ImGui's
//! style set from them. Sizes are in the design's pixels, which `gui.px` scales to the display.

const std = @import("std");
const c = @import("c");

/// A colour as ImGui takes it: red in the low byte, then green, blue and alpha.
pub const Color = u32;

/// The colour `hex`, written as `0xRRGGBB`, opaque.
pub fn rgb(comptime hex: u24) Color {
    const red: u32 = (hex >> 16) & 0xff;
    const green: u32 = (hex >> 8) & 0xff;
    const blue: u32 = hex & 0xff;
    return red | green << 8 | blue << 16 | 0xff << 24;
}

/// `color` with an alpha of `opacity`, from 0 to 1.
pub fn fade(color: Color, opacity: f32) Color {
    const alpha: u32 = @intFromFloat(std.math.clamp(opacity, 0, 1) * 255 + 0.5);
    return (color & 0x00ff_ffff) | alpha << 24;
}

/// The opaque colour of these amounts of red, green and blue.
pub fn fromBytes(bytes: [3]u8) Color {
    return @as(u32, bytes[0]) | @as(u32, bytes[1]) << 8 | @as(u32, bytes[2]) << 16 | 0xff << 24;
}

/// The opaque colour that `color` makes over `under`, with an alpha of `opacity`.
pub fn over(color: Color, opacity: f32, under: Color) Color {
    var bytes: [3]u8 = undefined;
    for (&bytes, 0..) |*byte, index| {
        const shift: u5 = @intCast(8 * index);
        const top: f32 = @floatFromInt((color >> shift) & 0xff);
        const bottom: f32 = @floatFromInt((under >> shift) & 0xff);
        byte.* = @intFromFloat(@round(top * opacity + bottom * (1 - opacity)));
    }
    return fromBytes(bytes);
}

/// How light an opaque colour is, from 0 to 1, as the web's accessibility guidelines (WCAG) count it.
pub fn luminance(color: Color) f32 {
    var sum: f32 = 0;
    for ([_]f32{ 0.2126, 0.7152, 0.0722 }, 0..) |part, index| {
        const shift: u5 = @intCast(8 * index);
        const level = @as(f32, @floatFromInt((color >> shift) & 0xff)) / 255;
        sum += part * if (level <= 0.04045) level / 12.92 else std.math.pow(f32, (level + 0.055) / 1.055, 2.4);
    }
    return sum;
}

/// How well a text of the colour `a` stands out on `b`, from 1 to 21, by the same guidelines.
pub fn contrast(a: Color, b: Color) f32 {
    const first = luminance(a);
    const second = luminance(b);
    return (@max(first, second) + 0.05) / (@min(first, second) + 0.05);
}

/// What the guidelines ask of a text of any size.
pub const least_contrast = 4.5;

pub fn vec4(color: Color) c.ImVec4 {
    return .{
        .x = @as(f32, @floatFromInt(color & 0xff)) / 255,
        .y = @as(f32, @floatFromInt((color >> 8) & 0xff)) / 255,
        .z = @as(f32, @floatFromInt((color >> 16) & 0xff)) / 255,
        .w = @as(f32, @floatFromInt(color >> 24)) / 255,
    };
}

pub const ground = rgb(0x07080c);
pub const panel = rgb(0x10131b);
pub const popup = rgb(0x121620);
pub const field = rgb(0x11141c);
pub const button = rgb(0x161a24);
pub const button_hover = rgb(0x1d2230);
pub const button_pressed = rgb(0x232938);
pub const button_off = rgb(0x12151d);
pub const border = rgb(0x262d3d);
pub const divider = rgb(0x1a1f2b);
pub const row_hover = rgb(0x171b26);
pub const scroll_grab = rgb(0x1d2230);
pub const scroll_grab_hover = rgb(0x2c3446);

/// The colours of the texts, which a look can change.
pub const Texts = struct {
    normal: Color = rgb(0xe8eaf0),
    strong: Color = rgb(0xf3f4f7),
    muted: Color = rgb(0x9aa3b5),
    off: Color = rgb(0x5d6679),
};

const neutral_texts: Texts = .{};
pub var text = neutral_texts.normal;
pub var text_strong = neutral_texts.strong;
pub var text_muted = neutral_texts.muted;
pub var text_off = neutral_texts.off;

/// Gives the texts that follow the colours `texts`.
pub fn setTexts(texts: Texts) void {
    text = texts.normal;
    text_strong = texts.strong;
    text_muted = texts.muted;
    text_off = texts.off;
    const colors = &c.ImGui_GetStyle().*.Colors;
    colors[@intCast(c.ImGuiCol_Text)] = vec4(text);
    colors[@intCast(c.ImGuiCol_TextDisabled)] = vec4(text_off);
}

/// What went wrong.
pub const problem = rgb(0xf0827a);

/// The main action, the focus and the selection.
pub const accent = rgb(0xf08a2c);
pub const accent_hover = rgb(0xf6a259);
pub const accent_pressed = rgb(0xc96d1c);
pub const on_accent = rgb(0x170b02);

/// The style ImGui starts with.
var defaults: ?c.ImGuiStyle = null;

/// Sets ImGui's style, with sizes scaled by `scale`. It starts from ImGui's own defaults each time,
/// so that it can be applied again when the window moves to a display with another scale.
pub fn apply(scale: f32) void {
    const style = c.ImGui_GetStyle();
    if (defaults) |initial| style.* = initial else defaults = style.*;
    style.*.WindowPadding = .{ .x = 0, .y = 0 };
    style.*.WindowRounding = 0;
    style.*.WindowBorderSize = 0;
    style.*.ChildRounding = 0;
    style.*.ChildBorderSize = 0;
    style.*.PopupRounding = 6;
    style.*.PopupBorderSize = 1;
    style.*.FramePadding = .{ .x = 12, .y = 8 };
    style.*.FrameRounding = 4;
    style.*.FrameBorderSize = 1;
    style.*.ItemSpacing = .{ .x = 8, .y = 8 };
    style.*.ItemInnerSpacing = .{ .x = 8, .y = 4 };
    style.*.ScrollbarSize = 12;
    style.*.ScrollbarRounding = 4;
    style.*.GrabMinSize = 12;
    style.*.GrabRounding = 4;
    c.ImGuiStyle_ScaleAllSizes(style, scale);
    style.*.FontScaleDpi = scale;

    for ([_]struct { c_int, Color }{
        .{ c.ImGuiCol_Text, text },
        .{ c.ImGuiCol_TextDisabled, text_off },
        .{ c.ImGuiCol_WindowBg, ground },
        .{ c.ImGuiCol_ChildBg, fade(ground, 0) },
        .{ c.ImGuiCol_PopupBg, popup },
        .{ c.ImGuiCol_Border, border },
        .{ c.ImGuiCol_FrameBg, field },
        .{ c.ImGuiCol_FrameBgHovered, button_hover },
        .{ c.ImGuiCol_FrameBgActive, button_hover },
        .{ c.ImGuiCol_ScrollbarBg, fade(ground, 0) },
        .{ c.ImGuiCol_ScrollbarGrab, scroll_grab },
        .{ c.ImGuiCol_ScrollbarGrabHovered, scroll_grab_hover },
        .{ c.ImGuiCol_ScrollbarGrabActive, scroll_grab_hover },
        .{ c.ImGuiCol_CheckMark, accent },
        .{ c.ImGuiCol_CheckboxSelectedBg, field },
        .{ c.ImGuiCol_SliderGrab, accent },
        .{ c.ImGuiCol_SliderGrabActive, accent_hover },
        .{ c.ImGuiCol_Button, button },
        .{ c.ImGuiCol_ButtonHovered, button_hover },
        .{ c.ImGuiCol_ButtonActive, button_pressed },
        .{ c.ImGuiCol_Header, row_hover },
        .{ c.ImGuiCol_HeaderHovered, row_hover },
        .{ c.ImGuiCol_HeaderActive, button_hover },
        .{ c.ImGuiCol_Separator, divider },
        .{ c.ImGuiCol_PlotHistogram, accent },
        .{ c.ImGuiCol_NavCursor, accent },
        .{ c.ImGuiCol_ModalWindowDimBg, fade(ground, 0.7) },
    }) |entry| style.*.Colors[@intCast(entry[0])] = vec4(entry[1]);
}

test fade {
    try std.testing.expectEqual(0xff33_2211, rgb(0x112233));
    try std.testing.expectEqual(0x8033_2211, fade(rgb(0x112233), 0.5));
}

test contrast {
    try std.testing.expectApproxEqAbs(21, contrast(rgb(0xffffff), rgb(0x000000)), 0.01);
    try std.testing.expectApproxEqAbs(4.54, contrast(rgb(0x767676), rgb(0xffffff)), 0.01);
    try std.testing.expectEqual(rgb(0x804000), over(rgb(0xff8000), 0.5, rgb(0x000000)));
}
