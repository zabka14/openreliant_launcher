//! Where a screen's controls go. A screen names the slots it uses and puts its controls in them; it
//! never places them itself. The neutral look lays the slots out here, and another look, such as one
//! read from a disc, can give a rectangle for each slot instead.

const std = @import("std");

/// The places of a screen, from its top to its bottom.
pub const Slot = enum {
    title,
    /// What the screen says.
    text,
    /// What the screen is for, when that isn't text: fields, a list.
    content,
    /// How far a long operation is.
    progress,
    buttons,
};

/// The slots a screen uses.
pub const Slots = std.EnumSet(Slot);

/// A rectangle in the design's pixels, from the window's top left corner.
pub const Rect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,

    pub const none: Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 };
};

/// A rectangle for each slot, `Rect.none` for the ones the screen doesn't use.
pub const Layout = std.EnumArray(Slot, Rect);

const margin = 48;
const max_width = 864;
const gap = 16;
const title_height = 48;
const progress_height = 48;
const buttons_height = 44;
/// The text's height above a content: three lines.
const text_height = 72;

/// The neutral look's layout of a window `width` by `height` design pixels: one column in the
/// middle, with the title and the text at its top, the progress and the buttons at its bottom, and
/// the content, or else the text, in what is left. A window too small for that loses the bottom.
pub fn neutral(width: f32, height: f32, used: Slots) Layout {
    var layout: Layout = .initFill(.none);
    const column = @min(max_width, @max(0, width - 2 * margin));
    const x = (width - column) / 2;

    var top: f32 = margin;
    const stretched: Slot = if (used.contains(.content)) .content else .text;
    for ([_]struct { Slot, f32 }{ .{ .title, title_height }, .{ .text, text_height } }) |fixed| {
        const slot, const slot_height = fixed;
        if (!used.contains(slot) or slot == stretched) continue;
        layout.set(slot, .{ .x = x, .y = top, .width = column, .height = slot_height });
        top += slot_height + gap;
    }

    var bottom_height: f32 = 0;
    if (used.contains(.progress)) bottom_height += progress_height + gap;
    if (used.contains(.buttons)) bottom_height += buttons_height + gap;
    // The end of the stretched slot, which the bottom follows.
    const end = @max(top, height - margin - bottom_height);
    if (used.contains(stretched)) layout.set(stretched, .{ .x = x, .y = top, .width = column, .height = end - top });

    var y = end + gap;
    for ([_]struct { Slot, f32 }{ .{ .progress, progress_height }, .{ .buttons, buttons_height } }) |fixed| {
        const slot, const slot_height = fixed;
        if (!used.contains(slot)) continue;
        layout.set(slot, .{ .x = x, .y = y, .width = column, .height = slot_height });
        y += slot_height + gap;
    }
    return layout;
}

/// Gives the buttons `extra` more height, at the cost of what is above them.
pub fn raiseButtons(layout: *Layout, extra: f32) void {
    const buttons = layout.getPtr(.buttons);
    buttons.y -= extra;
    buttons.height += extra;
    const progress = layout.getPtr(.progress);
    if (progress.height > 0) progress.y = @min(progress.y, buttons.y - gap - progress.height);
    const end = if (progress.height > 0) progress.y else buttons.y;
    for ([_]Slot{ .text, .content }) |slot| {
        const rect = layout.getPtr(slot);
        rect.height = @max(0, @min(rect.height, end - gap - rect.y));
    }
}

const testing = std.testing;

const window_sizes = [_][2]f32{ .{ 640, 480 }, .{ 960, 600 }, .{ 2560, 1400 }, .{ 300, 100 } };

test "every slot is inside the window it is made for, and none covers another" {
    for (window_sizes) |size| {
        for ([_]Slots{ .full, .initMany(&.{ .title, .text, .buttons }), .initMany(&.{ .title, .text, .progress }), .initMany(&.{ .content, .buttons }), .empty }) |used| {
            const layout = neutral(size[0], size[1], used);
            for (std.enums.values(Slot)) |slot| {
                const rect = layout.get(slot);
                try testing.expect(rect.width >= 0 and rect.height >= 0);
                if (!used.contains(slot)) {
                    try testing.expectEqual(Rect.none, rect);
                    continue;
                }
                try testing.expect(rect.x >= 0 and rect.x + rect.width <= size[0]);
                // 300 by 100 is under the smallest window the launcher allows, and loses the bottom.
                if (size[1] >= 480) try testing.expect(rect.y + rect.height <= size[1]);
                for (std.enums.values(Slot)) |other| {
                    if (@backingInt(other) <= @backingInt(slot) or !used.contains(other)) continue;
                    const below = layout.get(other);
                    try testing.expect(rect.y + rect.height <= below.y);
                }
            }
        }
    }
}

test "at the design's size, the title is at the top and the buttons at the bottom" {
    const layout = neutral(960, 600, .full);
    try testing.expect(layout.get(.title).y < 80);
    const buttons = layout.get(.buttons);
    try testing.expect(buttons.y + buttons.height > 520 and buttons.y + buttons.height <= 600);
    // The content takes most of the room.
    try testing.expect(layout.get(.content).height > 200);
}

test "without content, the text takes its room" {
    const with = neutral(960, 600, .full).get(.text);
    const without = neutral(960, 600, .initMany(&.{ .title, .text, .buttons })).get(.text);
    try testing.expect(without.height > with.height + 200);
}

test "in a wide window the column stays narrow enough to read, in the middle" {
    const title = neutral(2560, 1400, .full).get(.title);
    try testing.expect(title.width <= 900);
    try testing.expectApproxEqAbs(1280, title.x + title.width / 2, 1);
}
