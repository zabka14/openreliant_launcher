//! The shapes of OpenReliant's website, which the launcher draws its controls with: panels and
//! buttons with two corners cut, as the game's windows have them, the display's corner brackets, and
//! the starry ground behind every page. Sizes are in ImGui's pixels unless a name says otherwise.

const std = @import("std");
const c = @import("c");

const gui = @import("gui.zig");
const theme = @import("theme.zig");

/// How much of a corner is cut, in the design's pixels: the top left and the bottom right.
pub const corner = 10;
/// The length and the thickness of a bracket's arms, in the design's pixels.
const bracket_arm = 14;
const bracket_thickness = 2;

/// The corners of the rectangle from `min` to `max`, with the top left one and the bottom right one cut
/// by `cut_by`, clockwise from the top.
fn outline(min: c.ImVec2, max: c.ImVec2, cut_by: f32) [6]c.ImVec2 {
    const most = @min(cut_by, (max.x - min.x) / 2, (max.y - min.y) / 2);
    return .{
        .{ .x = min.x + most, .y = min.y },
        .{ .x = max.x, .y = min.y },
        .{ .x = max.x, .y = max.y - most },
        .{ .x = max.x - most, .y = max.y },
        .{ .x = min.x, .y = max.y },
        .{ .x = min.x, .y = min.y + most },
    };
}

/// A shape with its corners cut, filled with `fill`, and with an edge of a pixel in `edge` when it
/// isn't null.
pub fn cut(list: *c.ImDrawList, min: c.ImVec2, max: c.ImVec2, fill: theme.Color, edge: ?theme.Color) void {
    const points = outline(min, max, gui.px(corner));
    c.ImDrawList_AddConvexPolyFilled(list, &points, points.len, fill);
    const color = edge orelse return;
    // Inside the shape, as the website's inset shadow is.
    const half = gui.px(0.5);
    const inner = outline(.{ .x = min.x + half, .y = min.y + half }, .{ .x = max.x - half, .y = max.y - half }, gui.px(corner) - half);
    c.ImDrawList_AddPolyline(list, &inner, inner.len, color, gui.px(1), c.ImDrawFlags_Closed);
}

/// The display's brackets in the four corners of the rectangle, in `color`.
pub fn brackets(list: *c.ImDrawList, min: c.ImVec2, max: c.ImVec2, color: theme.Color) void {
    const arm = gui.px(bracket_arm);
    const thick = gui.px(bracket_thickness);
    for ([_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |side| {
        const x = if (side[0] == 0) min.x else max.x;
        const y = if (side[1] == 0) min.y else max.y;
        const across: f32 = if (side[0] == 0) 1 else -1;
        const down: f32 = if (side[1] == 0) 1 else -1;
        rect(list, x, y, x + across * arm, y + down * thick, color);
        rect(list, x, y, x + across * thick, y + down * arm, color);
    }
}

/// A rectangle between two corners given in any order.
fn rect(list: *c.ImDrawList, x0: f32, y0: f32, x1: f32, y1: f32, color: theme.Color) void {
    c.ImDrawList_AddRectFilled(list, .{ .x = @min(x0, x1), .y = @min(y0, y1) }, .{ .x = @max(x0, x1), .y = @max(y0, y1) }, color);
}

/// A star of the ground: where it is, as a share of the window's width and height, its size in the
/// design's pixels, and how bright it is.
const Star = struct { x: f32, y: f32, size: f32, light: f32 };

/// The website's stars, and as many more for a window that is wider than its pages.
const stars = [_]Star{
    .{ .x = 0.12, .y = 0.18, .size = 1, .light = 0.53 },
    .{ .x = 0.72, .y = 0.09, .size = 1, .light = 0.4 },
    .{ .x = 0.38, .y = 0.62, .size = 1, .light = 0.33 },
    .{ .x = 0.88, .y = 0.44, .size = 1, .light = 0.47 },
    .{ .x = 0.55, .y = 0.88, .size = 1, .light = 0.27 },
    .{ .x = 0.25, .y = 0.80, .size = 1.5, .light = 0.4 },
    .{ .x = 0.93, .y = 0.76, .size = 1, .light = 0.33 },
    .{ .x = 0.05, .y = 0.47, .size = 1, .light = 0.3 },
    .{ .x = 0.63, .y = 0.33, .size = 1, .light = 0.25 },
    .{ .x = 0.81, .y = 0.94, .size = 1.5, .light = 0.35 },
    .{ .x = 0.46, .y = 0.05, .size = 1, .light = 0.3 },
    .{ .x = 0.97, .y = 0.21, .size = 1, .light = 0.4 },
};

/// The glows of the ground, as the website's radial gradients: where their middle is, as a share of
/// the window, their colour, and how far they reach, as a share of the window's longest side.
const Glow = struct { x: f32, y: f32, color: theme.Color, reach: f32 };

const glows = [_]Glow{
    .{ .x = 0.8, .y = -0.1, .color = theme.rgb(0x3a1d0c), .reach = 0.55 },
    .{ .x = -0.1, .y = 1.1, .color = theme.rgb(0x101a3a), .reach = 0.5 },
};

/// How strong a glow is in its middle, as the sum of its rings, and the rings it is drawn with, from
/// its edge to its middle, each a little brighter.
const glow_strength = 0.75;
const glow_rings = 48;

/// Draws the ground of a page that fills the rectangle, under what comes after.
pub fn ground(list: *c.ImDrawList, min: c.ImVec2, max: c.ImVec2) void {
    const width = max.x - min.x;
    const height = max.y - min.y;
    c.ImDrawList_PushClipRect(list, min, max, true);
    defer c.ImDrawList_PopClipRect(list);
    for (glows) |glow| {
        const middle: c.ImVec2 = .{ .x = min.x + glow.x * width, .y = min.y + glow.y * height };
        const reach = glow.reach * @max(width, height);
        // Each ring covers the ones under it, so that the glow is brightest in the middle.
        for (0..glow_rings) |ring| {
            const share = 1 - @as(f32, @floatFromInt(ring)) / glow_rings;
            c.ImDrawList_AddCircleFilled(list, middle, reach * share, theme.fade(glow.color, glow_strength / @as(f32, glow_rings)), 96);
        }
    }
    for (stars) |star| {
        const at: c.ImVec2 = .{ .x = min.x + star.x * width, .y = min.y + star.y * height };
        c.ImDrawList_AddCircleFilled(list, at, gui.px(star.size) / 2 + 0.5, theme.fade(theme.rgb(0xffffff), star.light), 8);
    }
}

test outline {
    const points = outline(.{ .x = 0, .y = 0 }, .{ .x = 100, .y = 40 }, 10);
    try std.testing.expectEqual(c.ImVec2{ .x = 10, .y = 0 }, points[0]);
    try std.testing.expectEqual(c.ImVec2{ .x = 100, .y = 30 }, points[2]);
    try std.testing.expectEqual(c.ImVec2{ .x = 0, .y = 10 }, points[5]);
    // A small shape keeps its four sides.
    const small = outline(.{ .x = 0, .y = 0 }, .{ .x = 8, .y = 6 }, 10);
    try std.testing.expectEqual(c.ImVec2{ .x = 3, .y = 0 }, small[0]);
}
