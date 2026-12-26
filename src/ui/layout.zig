//! Where a screen's controls go. A screen names the slots it uses and puts its controls in them; it
//! never places them itself. The neutral look lays the slots out here, and another look, such as one
//! read from a disc, can give a rectangle for each slot instead.

const std = @import("std");

const look = @import("../core/look.zig");

pub const Slot = look.Slot;
/// In the design's pixels, from the window's top left corner.
pub const Rect = look.Rect;

/// The slots a screen uses.
pub const Slots = std.EnumSet(Slot);

/// A rectangle for each slot, `Rect.none` for the ones the screen doesn't use.
pub const Layout = std.EnumArray(Slot, Rect);

const margin = 48;
const max_width = 864;
/// Between two slots.
pub const gap = 16;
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
    if (extra == 0) return;
    const buttons = layout.getPtr(.buttons);
    buttons.y -= extra;
    buttons.height += extra;
    const progress = layout.getPtr(.progress);
    if (progress.height > 0) progress.y = @min(progress.y, buttons.y - gap - progress.height);
    for ([_]Slot{ .text, .content }) |slot| {
        const rect = layout.getPtr(slot);
        // A look may have the progress above the rest.
        const end = if (progress.height > 0 and progress.y >= rect.y) progress.y else buttons.y;
        rect.height = @max(0, @min(rect.height, end - gap - rect.y));
    }
}

/// Where a picture of `size` goes in a window `width` by `height` design pixels: whole, as large as it
/// can be, in the middle.
pub fn whole(width: f32, height: f32, size: [2]f32) Rect {
    const scale = @min(width / size[0], height / size[1]);
    const shown_width = size[0] * scale;
    const shown_height = size[1] * scale;
    return .{ .x = (width - shown_width) / 2, .y = (height - shown_height) / 2, .width = shown_width, .height = shown_height };
}

/// The smallest slot that a look can give, in the design's pixels. A shorter one couldn't be read.
fn least(slot: Slot) [2]f32 {
    return switch (slot) {
        .title => .{ 240, title_height },
        .text => .{ 240, text_height },
        .content => .{ 400, 160 },
        .progress => .{ 240, progress_height },
        .buttons => .{ 240, buttons_height },
    };
}

/// The layout of a window with a look, whose picture of `size` has `rects` for some of the slots, in
/// its own pixels, of which the buttons take the height alone. The others have the neutral look's places, and the content what is left between
/// what is above it and what is under it. Null when the look has no place for any of them, or when a
/// slot would be too small, out of the window, or over another: the neutral layout then serves.
pub fn dressed(width: f32, height: f32, used: Slots, size: [2]f32, rects: std.EnumArray(Slot, ?Rect)) ?Layout {
    const plain = neutral(width, height, used);
    const picture = whole(width, height, size);
    const scale = picture.width / size[0];
    var layout = plain;
    var any = false;
    for (std.enums.values(Slot)) |slot| {
        const rect = rects.get(slot) orelse continue;
        if (!used.contains(slot)) continue;
        any = true;
        // The launcher's buttons stand side by side, and need the whole column.
        const column = plain.get(slot);
        layout.set(slot, if (slot == .buttons) .{ .x = column.x, .y = picture.y + rect.y * scale, .width = column.width, .height = rect.height * scale } else .{ .x = picture.x + rect.x * scale, .y = picture.y + rect.y * scale, .width = rect.width * scale, .height = rect.height * scale });
    }
    if (!any) return null;
    if (used.contains(.content) and rects.get(.content) == null) {
        const content = layout.getPtr(.content);
        content.y = margin;
        for ([_]Slot{ .title, .text }) |slot| if (used.contains(slot)) {
            content.y = @max(content.y, layout.get(slot).y + layout.get(slot).height + gap);
        };
        var end = height - margin;
        for ([_]Slot{ .progress, .buttons }) |slot| if (used.contains(slot)) {
            end = @min(end, layout.get(slot).y - gap);
        };
        content.height = end - content.y;
    }
    for (std.enums.values(Slot)) |slot| {
        if (!used.contains(slot)) continue;
        const rect = layout.get(slot);
        const least_width, const least_height = least(slot);
        if (!(rect.width >= least_width and rect.height >= least_height)) return null;
        if (!(rect.x >= 0 and rect.y >= 0 and rect.x + rect.width <= width and rect.y + rect.height <= height)) return null;
        for (std.enums.values(Slot)) |other| {
            if (other == slot or !used.contains(other)) continue;
            const beside = layout.get(other);
            const apart = rect.x + rect.width <= beside.x or beside.x + beside.width <= rect.x or
                rect.y + rect.height <= beside.y or beside.y + beside.height <= rect.y;
            if (!apart) return null;
        }
    }
    return layout;
}

const testing = std.testing;

test "a look's picture is whole, in the middle of the window" {
    try testing.expectEqual(Rect{ .x = 80, .y = 0, .width = 800, .height = 600 }, whole(960, 600, .{ 640, 480 }));
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 640, .height = 480 }, whole(640, 480, .{ 640, 480 }));
}

test "a look gives places to slots, and the content takes what is left" {
    var rects: std.EnumArray(Slot, ?Rect) = .initFill(null);
    try testing.expectEqual(null, dressed(960, 600, .full, .{ 640, 480 }, rects));
    rects.set(.title, .{ .x = 40, .y = 20, .width = 400, .height = 60 });
    rects.set(.text, .{ .x = 40, .y = 90, .width = 400, .height = 80 });
    const layout = dressed(960, 600, .full, .{ 640, 480 }, rects).?;
    try testing.expectEqual(Rect{ .x = 130, .y = 25, .width = 500, .height = 75 }, layout.get(.title));
    try testing.expectEqual(neutral(960, 600, .full).get(.buttons), layout.get(.buttons));
    const text = layout.get(.text);
    const content = layout.get(.content);
    try testing.expect(content.y >= text.y + text.height);
    try testing.expect(content.y + content.height <= layout.get(.progress).y);
}

test "a look's buttons keep the column's width, since they stand side by side" {
    var rects: std.EnumArray(Slot, ?Rect) = .initFill(null);
    rects.set(.buttons, .{ .x = 400, .y = 400, .width = 155, .height = 50 });
    const buttons = dressed(960, 600, .full, .{ 640, 480 }, rects).?.get(.buttons);
    try testing.expectEqual(Rect{ .x = 48, .y = 500, .width = 864, .height = 62.5 }, buttons);
}

test "a look's places that a screen can't use are left for the neutral ones" {
    const size = [2]f32{ 640, 480 };
    for ([_]struct { Slot, Rect }{
        // Too small, over another slot, out of the window, and without room for the content.
        .{ .title, .{ .x = 40, .y = 20, .width = 30, .height = 10 } },
        .{ .text, .{ .x = 40, .y = 400, .width = 400, .height = 70 } },
        .{ .title, .{ .x = 400, .y = 20, .width = 400, .height = 60 } },
        .{ .text, .{ .x = 40, .y = 90, .width = 400, .height = 250 } },
    }) |case| {
        const slot, const rect = case;
        var rects: std.EnumArray(Slot, ?Rect) = .initFill(null);
        rects.set(slot, rect);
        try testing.expectEqual(null, dressed(960, 600, .full, size, rects));
    }
}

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
