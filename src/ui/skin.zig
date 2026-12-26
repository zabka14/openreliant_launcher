//! How a look is drawn: the background under a screen, a dark panel behind each of its slots so that
//! the text can be read on any picture, and the picture of the buttons. The program gives the look
//! before each frame. Without one, the screens have the neutral look.

const std = @import("std");
const c = @import("c");

const look = @import("../core/look.zig");
const gui = @import("gui.zig");
const layout = @import("layout.zig");
const theme = @import("theme.zig");

pub const Texture = struct {
    /// What Dear ImGui draws it by.
    id: u64,
    width: u32,
    height: u32,

    fn ref(texture: Texture) c.ImTextureRef {
        return .{ ._TexData = null, ._TexID = texture.id };
    }
};

pub const Background = struct {
    texture: Texture,
    placement: look.Placement,
};

pub const Button = struct {
    texture: Texture,
    /// How dark the panel between the picture and the words has to be.
    veil: f32,
};

/// The screen's background, and the picture of the buttons. The program sets both before a frame.
var background: ?Background = null;
var button: ?Button = null;
/// Whether the player pressed a button since `takePress`.
var pressed: bool = false;

/// Has the frame that comes drawn with these. Null for the neutral look's own.
pub fn wear(new_background: ?Background, new_button: ?Button) void {
    background = new_background;
    button = new_button;
    theme.setTexts(if (new_background) |shown| textsOf(shown.placement) else .{});
}

pub fn notePress() void {
    pressed = true;
}

pub fn takePress() bool {
    defer pressed = false;
    return pressed;
}

/// How dark the panel behind a slot is.
const panel_veil = 0.86;
/// How far a panel goes around its slot, in the design's pixels: half of what is between two slots,
/// so that their panels meet.
const panel_margin = layout.gap / 2;

/// The colours of the texts on a panel. The look's own are taken only when they can be read there.
fn textsOf(placement: look.Placement) theme.Texts {
    // The neutral look's discreet text is too dark for a panel over a light picture.
    var texts: theme.Texts = .{ .off = theme.rgb(0x8f98aa) };
    if (readable(placement.title)) |color| texts.strong = color;
    if (readable(placement.text)) |color| {
        texts.normal = color;
        texts.muted = color;
    }
    return texts;
}

fn readable(given: ?look.Color) ?theme.Color {
    const color = theme.fromBytes(given orelse return null);
    return if (theme.contrast(color, panelOver(.{ 255, 255, 255 })) >= theme.least_contrast) color else null;
}

/// The colour of a panel over a picture of the colour `under`.
fn panelOver(under: look.Color) theme.Color {
    return theme.over(theme.ground, panel_veil, theme.fromBytes(under));
}

/// Draws the background of a page that fills the window, and returns where its slots are. The buttons
/// have `extra` more height.
pub fn begin(width: f32, height: f32, used: layout.Slots, extra: f32) layout.Layout {
    var plain = layout.neutral(width, height, used);
    const shown = background orelse {
        layout.raiseButtons(&plain, extra);
        return plain;
    };
    const size: [2]f32 = .{ @floatFromInt(shown.texture.width), @floatFromInt(shown.texture.height) };
    var slots = layout.dressed(width, height, used, size, shown.placement.slots) orelse plain;
    layout.raiseButtons(&slots, extra);

    const drawing = c.ImGui_GetWindowDrawList();
    const picture = toWindow(layout.whole(width, height, size));
    c.ImDrawList_AddImage(drawing, shown.texture.ref(), picture[0], picture[1]);
    for (std.enums.values(layout.Slot)) |slot| {
        if (!used.contains(slot)) continue;
        const rect = slots.get(slot);
        // Between two slots that are nearer to each other, the panels meet in the middle.
        var above: f32 = panel_margin;
        var under: f32 = panel_margin;
        for (std.enums.values(layout.Slot)) |other| if (other != slot and used.contains(other)) {
            const near = slots.get(other);
            if (near.y + near.height <= rect.y) above = @min(above, (rect.y - near.y - near.height) / 2);
            if (rect.y + rect.height <= near.y) under = @min(under, (near.y - rect.y - rect.height) / 2);
        };
        const panel = toWindow(.{
            .x = rect.x - panel_margin,
            .y = rect.y - above,
            .width = rect.width + 2 * panel_margin,
            .height = above + rect.height + under,
        });
        c.ImDrawList_AddRectFilled(drawing, panel[0], panel[1], theme.fade(theme.ground, panel_veil));
    }
    return slots;
}

/// The corners of `rect` in ImGui's pixels.
fn toWindow(rect: layout.Rect) [2]c.ImVec2 {
    const window = c.ImGui_GetWindowPos();
    return .{
        .{ .x = window.x + @round(gui.px(rect.x)), .y = window.y + @round(gui.px(rect.y)) },
        .{ .x = window.x + @round(gui.px(rect.x + rect.width)), .y = window.y + @round(gui.px(rect.y + rect.height)) },
    };
}

/// What a button has in place of the neutral look's colours, from `begin` to `end`.
pub const Dress = struct {
    worn: bool,

    /// Draws the picture of a button of `size`, in ImGui's pixels, where the next control goes.
    pub fn begin(size: c.ImVec2, enabled: bool, main: bool) Dress {
        const picture = button orelse return .{ .worn = false };
        const from = c.ImGui_GetCursorScreenPos();
        const to: c.ImVec2 = .{ .x = from.x + size.x, .y = from.y + size.y };
        const drawing = c.ImGui_GetWindowDrawList();
        const tint = theme.fade(theme.rgb(0xffffff), if (enabled) 1 else 0.4);
        // The ends keep their shape, and the middle takes the width of the words.
        const width: f32 = @floatFromInt(picture.texture.width);
        const height: f32 = @floatFromInt(picture.texture.height);
        const edge = @min(width / 2, height / 2);
        const drawn_edge = @round(@min(size.x / 2, edge * size.y / height));
        const across = [_]f32{ from.x, from.x + drawn_edge, to.x - drawn_edge, to.x };
        const in_picture = [_]f32{ 0, edge / width, 1 - edge / width, 1 };
        for (0..3) |part| c.ImDrawList_AddImageEx(
            drawing,
            picture.texture.ref(),
            .{ .x = across[part], .y = from.y },
            .{ .x = across[part + 1], .y = to.y },
            .{ .x = in_picture[part], .y = 0 },
            .{ .x = in_picture[part + 1], .y = 1 },
            tint,
        );
        const inset = gui.px(4);
        c.ImDrawList_AddRectFilledEx(drawing, .{ .x = from.x + inset, .y = from.y + inset }, .{ .x = to.x - inset, .y = to.y - inset }, theme.fade(theme.ground, picture.veil), gui.px(4), 0);

        c.ImGui_PushStyleColor(c.ImGuiCol_Button, theme.fade(theme.ground, 0));
        c.ImGui_PushStyleColor(c.ImGuiCol_ButtonHovered, theme.fade(theme.rgb(0xffffff), hover));
        c.ImGui_PushStyleColor(c.ImGuiCol_ButtonActive, theme.fade(theme.ground, 0.4));
        c.ImGui_PushStyleColor(c.ImGuiCol_Border, if (main) theme.accent else theme.fade(theme.ground, 0));
        c.ImGui_PushStyleColor(c.ImGuiCol_Text, words);
        return .{ .worn = true };
    }

    pub fn end(dress: Dress) void {
        if (dress.worn) c.ImGui_PopStyleColorEx(5);
    }

    const words = theme.rgb(0xf3f4f7);
    /// How much lighter a button is under the mouse.
    const hover = 0.08;
};

/// The least veil that makes a button's words readable on the picture `rgba`, also under the mouse.
pub fn veilFor(rgba: []const u8) f32 {
    var lightest: theme.Color = theme.rgb(0x000000);
    var at: usize = 0;
    while (at < rgba.len) : (at += 4) {
        // What is clear shows the panel.
        if (rgba[at + 3] == 0) continue;
        const color = theme.fromBytes(rgba[at..][0..3].*);
        if (theme.luminance(color) > theme.luminance(lightest)) lightest = color;
    }
    var veil: f32 = 0;
    while (veil < 1) : (veil += 0.05) {
        const under = theme.over(theme.rgb(0xffffff), Dress.hover, theme.over(theme.ground, veil, lightest));
        if (theme.contrast(Dress.words, under) >= theme.least_contrast) return veil;
    }
    return 1;
}

const testing = std.testing;

test "every text can be read on a panel, whatever the picture and the look's colours" {
    for ([_]look.Color{ .{ 0, 0, 0 }, .{ 255, 255, 255 }, .{ 255, 255, 0 }, .{ 0, 255, 255 }, .{ 128, 128, 128 } }) |under| {
        const panel = panelOver(under);
        for ([_]?look.Color{ null, .{ 0, 0, 0 }, .{ 255, 255, 255 }, .{ 0, 0, 160 }, .{ 255, 220, 0 } }) |given| {
            const texts = textsOf(.{ .title = given, .text = given });
            for ([_]theme.Color{ texts.normal, texts.strong, texts.muted, texts.off, theme.problem, theme.accent }) |color| {
                try testing.expect(theme.contrast(color, panel) >= theme.least_contrast);
            }
        }
    }
    try testing.expectEqual(theme.rgb(0xffdc00), textsOf(.{ .title = .{ 255, 220, 0 } }).strong);
    try testing.expectEqual((theme.Texts{}).strong, textsOf(.{ .title = .{ 0, 0, 0 } }).strong);
}

test "a button's words can be read on any picture, and a dark one stays as it is" {
    try testing.expectEqual(0, veilFor(&.{ 20, 30, 40, 255 }));
    // The clear part doesn't count.
    try testing.expectEqual(0, veilFor(&.{ 20, 30, 40, 255, 255, 255, 255, 0 }));
    const veil = veilFor(&.{ 20, 30, 40, 255, 255, 255, 255, 255 });
    try testing.expect(veil > 0.3 and veil < 1);
}
