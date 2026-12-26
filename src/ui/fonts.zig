//! The fonts: the one the launcher carries, IBM Plex Sans, in two weights, and one with characters of
//! the same width, which is ImGui's own. ImGui draws each at any size.

const c = @import("c");

pub const Weight = enum {
    regular,
    semibold,
    /// For text whose columns are made with spaces.
    fixed,
};

/// The text sizes, in the design's pixels.
pub const size = struct {
    pub const title: f32 = 40;
    pub const body: f32 = 20;
    pub const small: f32 = 16;
};

var regular: *c.ImFont = undefined;
var semibold: *c.ImFont = undefined;
var fixed: *c.ImFont = undefined;

/// Adds the fonts to ImGui's atlas, once.
pub fn load() void {
    regular = add(@embedFile("IBMPlexSans-Regular.ttf"), false);
    semibold = add(@embedFile("IBMPlexSans-SemiBold.ttf"), false);
    fixed = c.ImFontAtlas_AddFontDefaultVector(c.ImGui_GetIO().*.Fonts, null).?;
    // The characters that ImGui's own lacks.
    _ = add(@embedFile("IBMPlexSans-Regular.ttf"), true);
}

/// `merge` adds the font's characters to those of the last one added.
fn add(data: []const u8, merge: bool) *c.ImFont {
    const config: c.ImFontConfig = .{
        .MergeMode = merge,
        // The data is the program's own, which the atlas must not free.
        .FontDataOwnedByAtlas = false,
        .GlyphMaxAdvanceX = @import("std").math.floatMax(f32),
        .RasterizerMultiply = 1,
        .RasterizerDensity = 1,
        .ExtraSizeScale = 1,
    };
    const atlas = c.ImGui_GetIO().*.Fonts;
    return c.ImFontAtlas_AddFontFromMemoryTTF(atlas, @constCast(data.ptr), @intCast(data.len), size.body, &config, null).?;
}

/// Draws the text that follows in `weight` at `pixels` design pixels, until `pop`.
pub fn push(weight: Weight, pixels: f32) void {
    c.ImGui_PushFontFloat(switch (weight) {
        .regular => regular,
        .semibold => semibold,
        .fixed => fixed,
    }, pixels);
}

pub fn pop() void {
    c.ImGui_PopFont();
}
