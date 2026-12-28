//! The fonts: IBM Plex Sans in two weights for the text, the faces of OpenReliant's website for the
//! titles and the buttons (Newtown, the face of the game's menus, and Rajdhani), and one with
//! characters of the same width, which is ImGui's own. ImGui draws each at any size.

const std = @import("std");
const c = @import("c");

pub const Weight = enum {
    regular,
    semibold,
    /// Titles and headings, as the website and the game's menus have them.
    title,
    /// The words of buttons and tabs, in capitals.
    display,
    /// For text whose columns are made with spaces.
    fixed,
};

/// The text sizes, in the design's pixels.
pub const size = struct {
    pub const title: f32 = 40;
    pub const body: f32 = 20;
    pub const small: f32 = 16;
};

/// Newtown's capitals fill most of its size, where Plex's fill two thirds: this brings them to the
/// height of Plex's at the same size, and its lines to theirs.
const newtown_scale = 0.62;

var loaded: std.EnumArray(Weight, *c.ImFont) = undefined;

/// Adds the fonts to ImGui's atlas, once.
pub fn load() void {
    const plex = @embedFile("IBMPlexSans-Regular.ttf");
    loaded.set(.regular, add(plex, false));
    loaded.set(.semibold, add(@embedFile("IBMPlexSans-SemiBold.ttf"), false));
    // Plex gives each of the others the characters that it lacks.
    loaded.set(.title, add(@embedFile("Newtown.ttf"), false));
    _ = add(plex, true);
    loaded.set(.display, add(@embedFile("Rajdhani-Bold.ttf"), false));
    _ = add(plex, true);
    loaded.set(.fixed, c.ImFontAtlas_AddFontDefaultVector(c.ImGui_GetIO().*.Fonts, null).?);
    _ = add(plex, true);
}

/// `merge` adds the font's characters to those of the last one added.
fn add(data: []const u8, merge: bool) *c.ImFont {
    const config: c.ImFontConfig = .{
        .MergeMode = merge,
        // The data is the program's own, which the atlas must not free.
        .FontDataOwnedByAtlas = false,
        .GlyphMaxAdvanceX = std.math.floatMax(f32),
        .RasterizerMultiply = 1,
        .RasterizerDensity = 1,
        .ExtraSizeScale = 1,
    };
    const atlas = c.ImGui_GetIO().*.Fonts;
    return c.ImFontAtlas_AddFontFromMemoryTTF(atlas, @constCast(data.ptr), @intCast(data.len), size.body, &config, null).?;
}

/// Draws the text that follows in `weight` at `pixels` design pixels, until `pop`.
pub fn push(weight: Weight, pixels: f32) void {
    c.ImGui_PushFontFloat(loaded.get(weight), if (weight == .title) pixels * newtown_scale else pixels);
}

pub fn pop() void {
    c.ImGui_PopFont();
}
